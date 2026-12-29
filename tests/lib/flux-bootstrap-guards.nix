{
  pkgs,
  erebonia,
}: let
  inherit (pkgs) lib;
  tree = import ../../lib/common/cluster/flux-tree.nix {
    inherit lib;
    host = "erebonia";
  };
  ciHosts =
    map (name: let
      inherit (pkgs.mmell.lib.data.network.forHost name) host;
    in ["${host.ipv4}/32" "${host.ipv6}/128"]) ["creil" "zeiss" "saint-arkh"];
  multusChart = import ./virtualization/multus-chart.nix {inherit pkgs;};
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule;

  # Avoid unrelated bootloader and filesystem assertions in these evaluation-only hosts.
  evaluate = module: k3s: let
    system = import (pkgs.path + "/nixos") {
      system = "x86_64-linux";
      configuration = {
        imports = [module];
        system.stateVersion = "26.05";
        boot.isContainer = true;
        services.k3s = k3s;
      };
    };
  in {
    inherit (system.config.services) k3s;
    manifests = builtins.attrNames system.config.services.k3s.manifests;
    charts = builtins.attrNames system.config.services.k3s.autoDeployCharts;
    failures = map (a: a.message) (lib.filter (a: !a.assertion) system.config.assertions);
  };
  # Production uses the flake revision as OCI provenance.
  git = withK3s {};
  withK3s = k3s: self: let
    cfg =
      (import (pkgs.path + "/nixos") {
        system = "x86_64-linux";
        configuration = {
          imports = [(import ./oci-fixture.nix {inherit pkgs self;}).module];
          system.stateVersion = "26.05";
          boot.isContainer = true;
          services.k3s =
            {
              enable = true;
              package = pkgs.mmell.k3s;
            }
            // k3s;
        };
      }).config;
    failures = map (a: a.message) (lib.filter (a: !a.assertion) cfg.assertions);
  in {
    inherit failures;
    inherit (cfg.services.flux.oci) layout;
    valid = failures == [];
    inherit (cfg.services.k3s) manifests;
  };
  rev = builtins.hashString "sha1" "git-test";
  inherit (import ./oci-fixture.nix {
    inherit pkgs;
    self = {inherit rev;};
  }) refs;
  clean = git {inherit rev;};
  bare = evaluate ../../modules/flux {};
  enabled = evaluate bootstrapModule;
  server = enabled {enable = true;};
  # Copy only the module into an independent store path. Force all three
  # sources below so lazy imports of host or shared manifests fail here.
  isolated = infrastructurePath:
    evaluate {
      imports = [(builtins.path {path = ../../modules/flux;})];
      services.flux.operator = {
        enable = true;
        chart = {
          name = "flux-operator";
          repo = "https://charts.example.invalid";
          version = "0.0.0";
          hash = lib.fakeHash;
        };
        operatorImage = {
          repository = "example.invalid/operator";
          tag = "v0.0.0";
        };
        distribution = {
          version = "0.0.0";
          registry = "example.invalid";
        };
        components = ["source-controller" "kustomize-controller"];
      };
      services.flux.git = {
        enable = true;
        revision = rev;
        caFile = builtins.toFile "test-ca" "synthetic CA";
        url = "https://example.invalid/cluster.git";
        inherit infrastructurePath;
      };
    } {enable = true;};
  sourceOnly = isolated null;
  standalone = isolated "./example/infra";
  serverRequired = ["Flux bootstrap requires an enabled k3s server."];
  app = import ../../apps/flux-preload-hashes.nix {
    inherit pkgs;
    systemPolicy = "system-policy.json";
  };
in
  assert clean.valid;
  assert clean.manifests.flux-infrastructure.target == "flux-infrastructure.yaml";
  assert clean.manifests.flux-root.target == "flux-root.yaml";
  # Check the real host inventory here instead of teaching the host about individual releases.
  assert builtins.attrNames erebonia.autoDeployCharts == ["flux-operator"];
  assert builtins.attrNames erebonia.manifests == ["flux-infrastructure" "flux-root" "oidc-admin-rbac" "runtimeclasses"];
  assert !(git {}).valid
  && !(git {rev = "main";}).valid
  && !(git {rev = "0000000000000000000000000000000000000000";}).valid
  && !(git {
    inherit rev;
    dirtyRev = "${rev}-dirty";
  }).valid;
  assert standalone.failures == [];
  assert builtins.all (item: item.source.drvPath != "") [
    standalone.k3s.autoDeployCharts.flux-operator
    standalone.k3s.manifests.flux-root
    standalone.k3s.manifests.flux-infrastructure
  ];
  assert sourceOnly.failures == [] && sourceOnly.manifests == [];
  assert bare.failures == [] && bare.charts == [];
  assert server.failures == [] && server.charts == ["flux-operator"];
  assert (enabled {}).failures == serverRequired;
  assert (enabled {
    enable = true;
    role = "agent";
  }).failures
  == serverRequired;
  assert (enabled {
    enable = true;
    # Only the conflicting chart key matters for this evaluation.
    autoDeployCharts.flux2 = {
      name = "flux2";
      repo = "https://charts.example.invalid";
      version = "0.0.0";
      hash = lib.fakeHash;
    };
  }).failures
  == ["Remove the community flux2 chart before enabling the Flux Operator bootstrap."];
    pkgs.runCommand "flux-bootstrap-guards" {
      nativeBuildInputs = [pkgs.jq pkgs.yq-go pkgs.kubernetes-helm pkgs.kustomize (pkgs.python3.withPackages (p: [p.pyyaml]))];
    } ''
      mkdir -p workstation/docs/operations
      cp -r ${tree}/. workstation/
      cp -r ${../../scripts} workstation/scripts
      cp ${../../docs/operations/retire-cert-manager.yaml} workstation/docs/operations/retire-cert-manager.yaml
      cp ${../../docs/operations/retire-multus.yaml} workstation/docs/operations/retire-multus.yaml
      python ${../../hosts/erebonia/tests/flux-infrastructure.py} workstation ${clean.manifests.flux-infrastructure.source} ${../../hosts/erebonia/tests/flux-inventory.yaml}
      python ${../../hosts/erebonia/tests/flux-ci.py} workstation '${builtins.toJSON ciHosts}'
      python ${../../hosts/erebonia/tests/flux-virtualization.py} workstation ${./virtualization} ${../../scripts/lib/kubevirt-current.jq} ${multusChart}
      bash ${./migrate-cert-manager.sh} "$PWD/workstation"
      python ${../../hosts/erebonia/tests/flux-platform.py} workstation \
        ${pkgs.mmell.lib.data.pki.root} ${pkgs.mmell.lib.data.pki.intermediate} \
        ${clean.manifests.flux-root.source} ${rev} ${clean.layout} '${builtins.toJSON refs}'
      export XDG_CONFIG_HOME=$PWD
      mkdir containers
      ln -s missing system-policy.json
      ln -s missing containers/policy.json
      expect_failure() {
        expected=$1
        shift
        if ${app.program} "$@" >hashes 2>error; then exit 1; fi
        test ! -s hashes
        grep -Fx "Cannot read Skopeo signature policy: $expected" error
      }
      expect_failure missing --policy missing
      expect_failure "$PWD/containers/policy.json"
      unlink containers/policy.json
      expect_failure system-policy.json
      touch "$out"
    ''
