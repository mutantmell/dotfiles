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
  git = withOwner "k3s";
  withOwner = owner: self: let
    cfg =
      (import (pkgs.path + "/nixos") {
        system = "x86_64-linux";
        configuration = {
          imports = [
            (import ../../hosts/erebonia/k3s/flux.nix {inherit pkgs self;})
            ../../hosts/erebonia/k3s/cert-manager.nix
          ];
          erebonia.certManagerOwner = owner;
          system.stateVersion = "26.05";
          boot.isContainer = true;
          services.k3s = {
            enable = true;
            package = pkgs.mmell.k3s;
          };
        };
      }).config;
  in {
    valid = lib.all (a: a.assertion) cfg.assertions;
    inherit (cfg.services.k3s) manifests autoDeployCharts;
    pilot = cfg.services.k3s.manifests.flux-pilot.content;
    resource = kind: lib.findSingle (item: item.kind == kind) null null cfg.services.k3s.manifests.flux-root.content;
  };
  rev = builtins.hashString "sha1" "git-test";
  clean = git {inherit rev;};
  held = withOwner "held" {inherit rev;};
  adopted = withOwner "flux" {inherit rev;};
  delivery = adopted.manifests.cert-manager-delivery.content;
  releaseRoot = (lib.findSingle (obj: obj.kind == "Kustomization") null null delivery).spec;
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
  assert clean.autoDeployCharts ? cert-manager && !(clean.manifests ? cert-manager-delivery);
  assert held.valid && held.manifests ? cert-manager-hold && !(held.manifests ? cert-manager-delivery);
  assert adopted.valid && adopted.manifests ? cert-manager-hold;
  assert lib.all (stage: stage.manifests ? stepca-clusterissuer && !(stage.autoDeployCharts ? cert-manager)) [held adopted];
  assert releaseRoot.sourceRef == root.sourceRef && releaseRoot.path == "${root.path}/cert-manager";
  assert releaseRoot.serviceAccountName != root.serviceAccountName && releaseRoot.targetNamespace == "flux-cert-manager" && !releaseRoot.prune;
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
      python - "${../.. + "/${root.path}"}" "${adopted.manifests.cert-manager-hold.source}" <<'PY'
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

      # This path is deliberately absent from the pilot inventory.
      child = path / "cert-manager"
      def load(name):
          return yaml.safe_load((child / name).read_text())
      assert load("kustomization.yaml")["resources"] == ["chart.yaml", "release.yaml"]
      chart = load("chart.yaml")
      assert chart["spec"]["url"] == "oci://quay.io/jetstack/charts/cert-manager"
      assert chart["spec"]["layerSelector"] == {"operation": "copy", "mediaType": "application/vnd.cncf.helm.chart.content.v1.tar+gzip"}
      assert set(chart["spec"]["ref"]) == {"digest"}
      hr = load("release.yaml")["spec"]
      assert hr["chartRef"] == {"kind": "OCIRepository", "name": chart["metadata"]["name"]}
      objects = list(yaml.safe_load_all(pathlib.Path(sys.argv[2]).read_text()))
      def guard(name):
          policy = next(o["spec"] for o in objects
                        if o["kind"] == "ValidatingAdmissionPolicy" and o["metadata"]["name"] == name)
          assert policy["failurePolicy"] == "Fail"
          assert any(o["kind"] == "ValidatingAdmissionPolicyBinding" and
                     o["spec"]["policyName"] == name and o["spec"]["validationActions"] == ["Deny"]
                     for o in objects)
          return [rule["expression"] for rule in policy["validations"]]
      assert any("object.spec.chartRef.name" in expr and repr(hr["chartRef"]["name"]) in expr
                 for expr in guard("adopt-cert-manager"))
      # Allow a reviewed second immutable tuple during a chart upgrade.
      source = chart["spec"]
      pins = [chart["metadata"]["name"], source["url"], source["ref"]["digest"],
              source["layerSelector"]["mediaType"], source["layerSelector"]["operation"]]
      assert any(all(repr(pin) in expr for pin in pins) for expr in guard("pin-cert-manager-chart"))
      assert hr["releaseName"] == hr["targetNamespace"] == hr["storageNamespace"] == "cert-manager"
      assert hr["serviceAccountName"] == "installer" and hr["values"]["crds"]["enabled"]
      assert hr["upgrade"]["remediation"] == {"retries": 0, "remediateLastFailure": False}
      values = hr["values"]
      images = [values] + [values[key] for key in ("webhook", "cainjector", "acmesolver", "startupapicheck")]
      for pin in [chart["spec"]["ref"]] + [item["image"] for item in images]:
          assert re.fullmatch(r"sha256:[0-9a-f]{64}", pin["digest"])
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
