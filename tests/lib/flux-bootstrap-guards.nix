{pkgs}: let
  inherit (pkgs) lib;
  inherit (import ../../lib/common/cluster/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule;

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
    charts = builtins.attrNames system.config.services.k3s.autoDeployCharts;
    failures = map (a: a.message) (lib.filter (a: !a.assertion) system.config.assertions);
  };
  # Production uses the flake revision. Exercise that binding independently
  # of the disposable Git remote's build-time commit substitution.
  git = withK3s {};
  withK3s = k3s: self: let
    cfg =
      (import (pkgs.path + "/nixos") {
        system = "x86_64-linux";
        configuration = {
          imports = [({config, ...}: import ../../hosts/erebonia/k3s/flux.nix {inherit pkgs config self;})];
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
    valid = failures == [];
    inherit (cfg.services.k3s) manifests;
  };
  rev = builtins.hashString "sha1" "git-test";
  clean = git {inherit rev;};
  bootstrap = ../../kubernetes/bootstrap/erebonia;
  adoption = {
    flux-platform.source = bootstrap + "/platform.yaml";
    flux-platform-roots.source = bootstrap + "/roots.yaml";
  };
  adopted = withK3s {manifests = adoption;} {inherit rev;};
  competing = withK3s {
    manifests = adoption;
    autoDeployCharts.cert-manager = {
      name = "cert-manager";
      repo = "https://charts.example.invalid";
      version = "1.20.2";
      hash = lib.fakeHash;
    };
  } {inherit rev;};
  competingIssuer = withK3s {
    manifests = adoption // {stepca-clusterissuer.content = [];};
  } {inherit rev;};
  missingBoundary = withK3s {
    manifests = lib.mkForce {inherit (adoption) flux-platform-roots;};
  } {inherit rev;};
  bare = evaluate ../../modules/flux {};
  enabled = evaluate bootstrapModule;
  server = enabled {enable = true;};
  serverRequired = ["Flux bootstrap requires an enabled k3s server."];
  app = import ../../apps/flux-preload-hashes.nix {
    inherit pkgs;
    systemPolicy = "system-policy.json";
  };
in
  assert clean.valid && adopted.valid;
  assert clean.manifests.flux-pilot.source == bootstrap + "/pilot.yaml";
  assert clean.manifests.flux-pilot.target == "flux-pilot.yaml";
  assert clean.manifests.flux-root.target == "flux-root.yaml";
  assert competing.failures == ["Platform adoption requires the pinned Flux source, platform boundary and retirement of the k3s cert-manager chart and issuer."];
  assert competingIssuer.failures == competing.failures && missingBoundary.failures == competing.failures;
  assert !(git {}).valid
  && !(git {rev = "main";}).valid
  && !(git {rev = "0000000000000000000000000000000000000000";}).valid
  && !(git {
    inherit rev;
    dirtyRev = "${rev}-dirty";
  }).valid;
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
      nativeBuildInputs = [pkgs.kustomize (pkgs.python3.withPackages (p: [p.pyyaml]))];
    } ''
      bash ${./flux-handoff.sh} ${../../hosts/erebonia/k3s/flux-handoff.sh}
      python ${./flux-platform.py} ${../../kubernetes} \
        ${pkgs.mmell.lib.data.pki.root} ${pkgs.mmell.lib.data.pki.intermediate} \
        ${clean.manifests.flux-root.source} ${rev}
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
