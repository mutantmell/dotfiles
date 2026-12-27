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
  git = withPlatform false {};
  withPlatform = platform: k3s: self: let
    cfg =
      (import (pkgs.path + "/nixos") {
        system = "x86_64-linux";
        configuration = {
          imports =
            [
              (import ../../hosts/erebonia/k3s/flux.nix {inherit pkgs self;})
            ]
            ++ lib.optional platform ../../hosts/erebonia/k3s/platform.nix;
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
    pilot = cfg.services.k3s.manifests.flux-pilot.content;
    resource = kind: lib.findSingle (item: item.kind == kind) null null cfg.services.k3s.manifests.flux-root.content;
  };
  rev = builtins.hashString "sha1" "git-test";
  clean = git {inherit rev;};
  adopted = withPlatform true {} {inherit rev;};
  competing = withPlatform true {
    autoDeployCharts.cert-manager = {
      name = "cert-manager";
      repo = "https://charts.example.invalid";
      version = "1.20.2";
      hash = lib.fakeHash;
    };
  } {inherit rev;};
  delivery = adopted.manifests.flux-platform.content;
  competingIssuer = withPlatform true {
    manifests.stepca-clusterissuer.content = [];
  } {inherit rev;};
  find = kind: name: lib.findSingle (obj: obj.kind == kind && obj.metadata.name == name) null null delivery;
  releaseRoot = (find "Kustomization" "platform").spec;
  issuerRoot = (find "Kustomization" "issuers").spec;
  withoutIssuers = import ../../kubernetes/platform.nix {
    inherit lib;
    inherit (root) path;
  };
  installer = find "ClusterRoleBinding" "install-platform";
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
  assert adopted.valid && !(clean.manifests ? flux-platform);
  assert competing.failures == ["Platform adoption requires the pinned Flux source and retirement of the k3s cert-manager chart and issuer."];
  assert competingIssuer.failures == competing.failures;
  assert releaseRoot.sourceRef == root.sourceRef && releaseRoot.path == "${root.path}/platform";
  assert releaseRoot.serviceAccountName == "publish-platform" && releaseRoot.targetNamespace == "flux-platform" && !releaseRoot.prune;
  assert releaseRoot.wait && issuerRoot.wait && !issuerRoot.prune;
  assert issuerRoot.dependsOn == [{name = "platform";}] && issuerRoot.sourceRef == root.sourceRef;
  assert map (check: check.kind) issuerRoot.healthCheckExprs == ["ClusterIssuer"];
  assert lib.hasInfix "has(status.conditions)" (builtins.head issuerRoot.healthCheckExprs).current;
  assert lib.hasInfix "c.observedGeneration == metadata.generation" (builtins.head issuerRoot.healthCheckExprs).current;
  assert issuerRoot.path == "${root.path}/issuers" && issuerRoot.serviceAccountName == "publish-issuers";
  assert !lib.any (obj: builtins.elem obj.metadata.name ["issuers" "publish-issuers"]) withoutIssuers;
  assert (find "ClusterRole" "publish-issuers").rules
  == [
    {
      apiGroups = ["cert-manager.io"];
      resources = ["clusterissuers"];
      resourceNames = ["step-ca"];
      verbs = ["get" "create" "patch"];
    }
  ];
  assert installer.roleRef.name == "cluster-admin";
  assert installer.subjects
  == [
    {
      kind = "ServiceAccount";
      namespace = "flux-platform";
      name = "install-platform";
    }
  ];
  assert (find "RoleBinding" "publish-platform").subjects
  == [
    {
      kind = "ServiceAccount";
      namespace = "flux-system";
      name = "publish-platform";
    }
  ];
  assert map (r: r.resources) (find "Role" "publish-platform").rules == [["helmreleases"] ["ocirepositories"]];
  assert (find "ValidatingAdmissionPolicyBinding" "isolate-platform").spec.validationActions == ["Deny"];
  assert (find "ValidatingAdmissionPolicyBinding" "publish-platform").spec.validationActions == ["Deny"];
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
      nativeBuildInputs = [pkgs.kustomize (pkgs.python3.withPackages (p: [p.pyyaml]))];
    } ''
      # The pilot has no remote bases, substitutions or child sources.
      kustomize build "${../../kubernetes}/clusters/erebonia/platform" > platform.yaml
      kustomize build "${../../kubernetes}/clusters/erebonia/issuers" > issuers.yaml
      python - "${../.. + "/${root.path}"}" <<'PY'
      import base64, json, pathlib, re, sys, yaml
      admission = ${builtins.toJSON (builtins.head (find "ValidatingAdmissionPolicy" "publish-platform").spec.validations).expression}
      issuer_names = ${builtins.toJSON (builtins.head (find "ClusterRole" "publish-issuers").rules).resourceNames}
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

      issuer, = yaml.safe_load_all(pathlib.Path("issuers.yaml").read_text())
      assert issuer["kind"] == "ClusterIssuer" and issuer["metadata"]["name"] == "step-ca"
      assert issuer_names == [issuer["metadata"]["name"]]
      acme = issuer["spec"]["acme"]
      assert acme["privateKeySecretRef"] == {"name": "step-ca-acme-account-key"}
      assert acme["server"] == "https://basel.internal.mutantmell.net/acme/acme/directory"
      assert base64.b64decode(acme["caBundle"], validate=True) == (
          pathlib.Path("${pkgs.mmell.lib.data.pki.root}").read_bytes()
          + pathlib.Path("${pkgs.mmell.lib.data.pki.intermediate}").read_bytes())
      assert acme["solvers"] == [{"http01": {"ingress": {"ingressClassName": "traefik"}}}]

      # This path is deliberately absent from the pilot inventory.
      objects = list(yaml.safe_load_all(pathlib.Path("platform.yaml").read_text()))
      chart, = [obj for obj in objects if obj["kind"] == "OCIRepository"]
      release, = [obj for obj in objects if obj["kind"] == "HelmRelease"]
      assert len(objects) == 2 and release["metadata"]["name"] == "cert-manager"
      assert chart["spec"]["url"] == "oci://quay.io/jetstack/charts/cert-manager"
      assert chart["spec"]["layerSelector"] == {"operation": "copy", "mediaType": "application/vnd.cncf.helm.chart.content.v1.tar+gzip"}
      assert set(chart["spec"]) == {"interval", "url", "ref", "layerSelector"}
      hr = release["spec"]
      enrollment = json.dumps({release["metadata"]["name"]: hr["targetNamespace"]}, separators=(",", ":"))
      assert enrollment + "[object.metadata.name] == object.spec.targetNamespace" in admission
      # Leave emergency suspension under operator control during recovery.
      assert "suspend" not in hr
      assert hr["chartRef"] == {"kind": "OCIRepository", "name": chart["metadata"]["name"]}
      assert hr["releaseName"] == hr["targetNamespace"] == hr["storageNamespace"] == "cert-manager"
      assert hr["install"]["createNamespace"] and "kubeConfig" not in hr
      assert hr["serviceAccountName"] == "install-platform" and hr["values"]["crds"]["enabled"]
      assert hr["upgrade"]["remediation"] == {"retries": 0, "remediateLastFailure": False}
      values = hr["values"]
      images = [values] + [values[key] for key in ("webhook", "cainjector", "acmesolver", "startupapicheck")]
      for pin in [chart["spec"]["ref"]] + [item["image"] for item in images]:
          assert set(pin) == {"digest"}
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
