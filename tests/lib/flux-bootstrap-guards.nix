{pkgs}: let
  inherit (pkgs) lib;
  inherit (import ../../kubernetes {inherit pkgs;}) bootstrapModule;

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
  git = self: let
    cfg =
      (import (pkgs.path + "/nixos") {
        system = "x86_64-linux";
        configuration = {
          imports = [(import ../../hosts/erebonia/k3s/flux.nix {inherit pkgs self;})];
          system.stateVersion = "26.05";
          boot.isContainer = true;
          services.k3s = {
            enable = true;
            package = pkgs.mmell.k3s;
          };
          services.flux-git.enable = true;
        };
      }).config;
  in {
    valid = lib.all (a: a.assertion) cfg.assertions;
    pilot = cfg.services.k3s.manifests.flux-pilot.content;
    resource = kind: lib.findSingle (item: item.kind == kind) null null cfg.services.k3s.manifests.flux-root.content;
  };
  rev = builtins.hashString "sha1" "git-test";
  clean = git {inherit rev;};
  source = (clean.resource "GitRepository").spec;
  root = (clean.resource "Kustomization").spec;
  trust = clean.resource "Secret";
  role = clean.resource "Role";
  namespace = builtins.head clean.pilot;
  policy = lib.last clean.pilot;
  bare = evaluate ../../modules/flux-bootstrap {};
  enabled = evaluate bootstrapModule;
  server = enabled {enable = true;};
  serverRequired = ["Flux bootstrap requires an enabled k3s server."];
  app = import ../../apps/flux-preload-hashes.nix {
    inherit pkgs;
    systemPolicy = "system-policy.json";
  };
in
  assert clean.valid && source.ref == {commit = rev;};
  assert source.secretRef.name == trust.metadata.name;
  assert trust.stringData == {"ca.crt" = builtins.readFile pkgs.mmell.lib.data.pki.root;};
  assert !(trust ? data);
  assert source.url == "https://forgejo.internal/mutantmell-net/dotfiles.git";
  assert root.path == "./kubernetes/clusters/erebonia" && root.serviceAccountName == "nixos" && root.targetNamespace == "flux-pilot";
  assert namespace.kind == "Namespace" && namespace.metadata.name == root.targetNamespace;
  assert namespace.metadata.labels."pod-security.kubernetes.io/enforce" == "restricted";
  assert policy.kind == "NetworkPolicy" && policy.metadata.namespace == root.targetNamespace;
  assert policy.spec
  == {
    podSelector = {};
    policyTypes = ["Ingress" "Egress"];
  };
  assert role.metadata.namespace == root.targetNamespace;
  assert map (rule: rule.resources) role.rules == [["deployments"] ["replicasets"] ["pods"]];
  assert lib.all (rule: rule.verbs == ["get" "list" "watch"]) (builtins.tail role.rules);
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
      nativeBuildInputs = [(pkgs.python3.withPackages (p: [p.pyyaml]))];
    } ''
      # The pilot has no remote bases, substitutions or child sources.
      python - "${../.. + "/${root.path}"}" <<'PY'
      import pathlib, re, sys, yaml
      path = pathlib.Path(sys.argv[1])
      assert yaml.safe_load((path / "kustomization.yaml").read_text()) == {
          "apiVersion": "kustomize.config.k8s.io/v1beta1",
          "kind": "Kustomization",
          "resources": ["pilot.yaml"],
      }
      deployment = yaml.safe_load((path / "pilot.yaml").read_text())
      assert deployment["kind"] == "Deployment" and deployment["metadata"]["name"] == "git-pilot"
      pod = deployment["spec"]["template"]["spec"]
      assert not pod["automountServiceAccountToken"]
      assert not pod.get("initContainers") and not pod.get("volumes")
      container, = pod["containers"]
      assert re.fullmatch(r"registry[.]k8s[.]io/pause@sha256:[0-9a-f]{64}", container["image"])
      PY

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
