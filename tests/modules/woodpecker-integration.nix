{pkgs}: let
  inherit (pkgs) lib;
  images =
    (import ../../hosts/erebonia/k3s/woodpecker-images.nix {
      inherit pkgs;
      nixpkgs = null;
    })
    // {
      # The common import script also expects a KubeVirt disk.
      ciWorker = pkgs.dockerTools.streamLayeredImage {
        name = "localhost/ci-worker-base";
        tag = "latest";
        contents = [pkgs.hello];
      };
    };
  inherit (import ../../lib/common/cluster/local-images {inherit pkgs images;}) refs;
  nextImages =
    images
    // {
      dotfilesCiNix = pkgs.dockerTools.buildLayeredImage {
        name = "localhost/dotfiles-ci-nix";
        tag = pkgs.mmell.lib.data.cluster.localTags.ci;
        contents = [pkgs.hello];
      };
    };
  nextRef =
    (import ../../lib/common/cluster/local-images {
      inherit pkgs;
      images = nextImages;
    }).refs.dotfilesCiNix;
  preload = pkgs.writeShellScript "preload" ''
    set -euo pipefail
    ${import ../../lib/common/cluster/local-images/preload.nix {inherit pkgs images;}}
  '';
  kyvernoImage = name: imageDigest: hash:
    pkgs.dockerTools.pullImage {
      imageName = "reg.kyverno.io/kyverno/${name}";
      inherit imageDigest hash;
      finalImageTag = "v1.18.1";
    };
  # Generate exactly the RPC contract spoken by the pinned agent.
  protocol = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/woodpecker-ci/woodpecker/v3.15.0/rpc/proto/woodpecker.proto";
    hash = "sha256-ybE1dnxGo73vimL5ryQxwfTVRTNTPhwFc/4Y+d0Rzwg=";
  };
  python = pkgs.python3.withPackages (p: [p.grpcio p.grpcio-tools]);
  coordinator = pkgs.runCommand "woodpecker-test-coordinator" {} ''
    mkdir "$out"
    cp ${protocol} woodpecker.proto
    ${python}/bin/python -m grpc_tools.protoc -I. --python_out="$out" --grpc_python_out="$out" woodpecker.proto
    cp ${./woodpecker-coordinator.py} "$out/server.py"
  '';
  fixture = import ../lib/woodpecker-fixture.nix {inherit pkgs images;};
  tree = ../../kubernetes;
  legacy =
    pkgs.mmell.lib.data.cluster.charts.kyverno
    // {
      targetNamespace = "kyverno";
      createNamespace = true;
      values = {
        admissionController.replicas = 1;
        backgroundController.enabled = false;
        reportsController.enabled = false;
        cleanupController.enabled = false;
      };
    };
  remote = pkgs.runCommand "ci-fixture" {nativeBuildInputs = [pkgs.gitMinimal pkgs.yq-go];} ''
    export HOME=$TMPDIR
    git init -b main
    git config user.name Test
    git config user.email test@example.org
    cp -r ${tree} kubernetes
    chmod u+w kubernetes/clusters/erebonia
    cp ${./flux-pilot/workload}/*.yaml kubernetes/clusters/erebonia/
    chmod -R u+w kubernetes
    # This fixture supplies Kyverno and the Kubernetes agent. The worker
    # with its KubeVirt dependency is exercised in virtualization-adoption.
    infra=kubernetes/infrastructure/erebonia
    yq -i '.resources = ["platform.yaml", "ci.yaml", "kyverno-root.yaml", "ci-workloads.yaml", "publisher-bindings.yaml"]' "$infra/kustomization.yaml"
    yq -i '.resources = ["build-policies-root.yaml", "woodpecker-agent-root.yaml"]' "$infra/ci/kustomization.yaml"
    root=kubernetes/clusters/erebonia
    yq -i '.spec.template.spec.containers[0].image = "docker.io/rancher/mirrored-pause@sha256:f548e0e8e3dc1896ca956272154dde3314e8cc4fde0a57577ee9fa1c63f5baf4"' "$root/pilot.yaml"
    # A local RPC server, Git origin and chart mirror keep the VM offline.
    sed -i 's/saint-arkh.internal/192.0.2.1/' "$root/woodpecker-agent/agent.yaml"
    yq -i '.spec.url = "https://10.42.0.1/charts" | .spec.certSecretRef.name = "nixos-git-ca"' "$root/kyverno-chart/repository.yaml"
    # dockerTools.pullImage preserves the upstream pin but rewrites manifest
    # bytes on import. Use the corresponding offline tag inside this VM.
    sed -i -E 's/@sha256:[0-9a-f]{64}//g' "$root/kyverno/release.yaml"
    git add kubernetes
    git commit -m fixture
    mkdir "$out"
    git rev-parse HEAD >"$out/revision"
    sed -i '/^  name: restrict-image-registry-in-builds/a\  labels: {fixture: second}' "$root/build-policies/policies.yaml"
    git commit -am second
    git rev-parse HEAD >"$out/second"
    mv .git "$out/proof.git"
  '';
  deployment = pkgs.runCommand "scheduler.json" {nativeBuildInputs = [pkgs.yq-go];} ''
    yq -o=json 'select(.kind=="Deployment")' ${tree}/clusters/erebonia/woodpecker-agent/agent.yaml > "$out"
    substituteInPlace "$out" --replace-fail '${"$"}{agent}' "$(cat ${refs.agent})" --replace-fail saint-arkh.internal 192.0.2.1
  '';
in
  pkgs.testers.runNixOSTest {
    name = "woodpecker-integration";
    nodes.machine = {config, ...}: let
      chartRepo = pkgs.runCommand "kyverno-helm-repository" {nativeBuildInputs = [pkgs.kubernetes-helm];} ''
        mkdir -p "$out"
        cp ${config.services.k3s.autoDeployCharts.kyverno.package} "$out/kyverno-3.8.1.tgz"
        helm repo index "$out"
      '';
      git = config.services.flux.git;
      template = import ./flux-pilot/legacy.nix {
        inherit pkgs;
        inherit (git) source;
      };
      # The VM's actual commit exists only after building the Git mirror.
      stage = revision: images: let
        delivery = import ../../lib/common/cluster/local-images/delivery.nix {
          inherit pkgs images;
          git.source = pkgs.runCommand "test-git.json" {} ''
            substitute ${git.source} "$out" --replace-fail ${git.revision} "$(cat ${remote}/${revision})"
          '';
        };
      in
        pkgs.writeShellScript "stage-${revision}" ''
          set -euo pipefail
          ${delivery.publish}
        '';
    in {
      config = lib.mkMerge [
        (import ./flux-git-server.nix {inherit pkgs remote chartRepo template;})
        {
          _module.args.self = {};
          services.flux.git = {
            revision = builtins.hashString "sha1" "fixture";
            url = "https://10.42.0.1/proof.git";
          };
          environment.systemPackages = [pkgs.jq pkgs.kubernetes-helm];
          environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
          environment.etc = {
            "handoff/scripts".source = ../../scripts;
            "handoff/docs/operations/retire-kyverno.yaml".source = ../../docs/operations/retire-kyverno.yaml;
            "stage".source = stage "revision" images;
            # Recreate #403's last direct roots only in the handoff VM.
            "legacy-roots".source = pkgs.writeShellScript "legacy-roots" ''
              set -eu
              dir=/var/lib/rancher/k3s/server/manifests
              infra=${tree}/infrastructure/erebonia
              ln -s "$infra/ci.yaml" "$dir/flux-ci.yaml"
              ln -s "$infra/kyverno-root.yaml" "$dir/flux-kyverno-root.yaml"
              for file in "$infra"/ci/*-root.yaml; do
                sed 's/${"$"}{ciSource}/ci-'"$(cat ${remote}/revision)"'/g' "$file" >"$dir/flux-$(basename "$file")"
              done
            '';
            "second".source = stage "second" nextImages;
          };

          systemd.tmpfiles.rules = ["L+ /var/lib/rancher/k3s - - - - /persist/k3s"];
          virtualisation = {
            memorySize = 5120;
            cores = 4;
            diskSize = 16384;
          };
          networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
          networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
          services.k3s = {
            enable = true;
            package = pkgs.mmell.k3s;
            disable = ["traefik" "servicelb" "metrics-server"];
            images = [
              config.services.k3s.package.airgap-images
              (kyvernoImage "kyverno" "sha256:dcd8cf6de2158cd8334fc728f9c4eb521e2c006320a59d69a9b91af87ac8f41c" "sha256-YPo68cHZna4LLP2m9n2OzxlBHXhBZ/nK4xQcjCRUU1o=")
              (kyvernoImage "kyvernopre" "sha256:e72b2309cde1d77de494c17e519dfe1dff9c1ee4d64327e80298a018bb612628" "sha256-ML8q1jDmZG+FwZZ36ZMCh+fI0mkfInQMMklKT+keTWQ=")
            ];
            autoDeployCharts.kyverno = legacy;
            manifests.flux-root.source = lib.mkForce "/run/proof/root.json";
            manifests.flux-infrastructure.enable = false;
            manifests.flux-pilot.source = ./flux-pilot/pilot.yaml;
            manifests.flux-platform.source = tree + "/infrastructure/erebonia/platform.yaml";
            manifests.woodpecker-ci.source = fixture.builds;
            manifests.woodpecker-ci-worker-vm.content = [
              {
                apiVersion = "v1";
                kind = "Namespace";
                metadata.name = "woodpecker-ci-workers";
              }
            ];
            manifests.kyverno-builds-policies.source = fixture.policies;
          };
        }
      ];
      imports = [../lib/test-minimal-base.nix ../../hosts/erebonia/k3s/runtimes.nix ../../hosts/erebonia/k3s/flux.nix];
    };
    testScript = ''
      import copy
      import json
      import shlex

      machine.start()
      k = "k3s kubectl "
      builds = k + "-n woodpecker-builds "
      policies = "require-runsc-in-builds pin-woodpecker-workspace-init restrict-image-registry-in-builds"
      try:
          machine.wait_until_succeeds("k3s crictl images", timeout=180)
          machine.succeed("${preload}")
          machine.wait_until_succeeds(k + "-n kyverno rollout status deploy/kyverno-admission-controller --timeout=10s", timeout=240)
          machine.wait_until_succeeds(k + "get clusterpolicies " + policies, timeout=150)
          machine.succeed(k + "wait --for=condition=Ready clusterpolicies " + policies + " --timeout=120s")
          machine.succeed("ip addr add 192.0.2.1/32 dev lo")
          machine.succeed("${python}/bin/python -u ${coordinator}/server.py ${refs.dotfilesCiNix} >/tmp/rpc.log 2>&1 &")
          machine.succeed(k + "-n woodpecker-system create secret generic woodpecker-agent-secret --from-literal=WOODPECKER_AGENT_SECRET=test-only")
          machine.succeed(k + "create -f ${deployment}")
          check = "PATH=${pkgs.jq}/bin:$PATH bash ${../../scripts/check-woodpecker-admission.sh}"
          machine.wait_until_succeeds(check, timeout=120)
          migrate = "cd /etc/handoff && bash scripts/lib/migrate-ci.sh "
          machine.succeed(migrate + "--prepare")
          machine.succeed("bash /etc/stage", "bash /etc/legacy-roots")
          machine.wait_until_succeeds(k + "-n flux-system wait --for=condition=Ready kustomization/kyverno-chart --timeout=10s", timeout=300)
          machine.succeed("rm -f /var/lib/rancher/k3s/server/manifests/kyverno.yaml")
          machine.succeed(migrate + "--agent")
          machine.succeed(migrate + "--agent")
          machine.succeed("helm history kyverno -n kyverno -o json | jq -e '.[-1].revision==2 and .[-1].status==\"deployed\"'")
          machine.fail(k + "get validatingadmissionpolicy/hold-kyverno")
          machine.fail(k + "get validatingadmissionpolicy/drain-woodpecker")
          machine.fail(k + "-n kube-system get helmcharts.helm.cattle.io/kyverno")
          flux = k + "-n flux-system "
          with subtest("Retire the live pilot, adopt CI publishers and preserve running resources"):
              machine.wait_until_succeeds(flux + "wait --for=condition=Ready kustomization/nixos --timeout=10s")
              def identities():
                  return [
                      machine.succeed(k + cmd + " -o jsonpath='{.metadata.uid}'")
                      for cmd in [
                          "-n flux-system get secret/nixos-git-ca",
                          "-n flux-system get gitrepository/nixos",
                          "-n flux-system get kustomization/woodpecker-agent",
                          "-n flux-system get role/publish-woodpecker-agent",
                          "-n flux-platform get helmrelease/kyverno",
                          "-n woodpecker-system get deployment/woodpecker-agent",
                          "get clusterpolicy/require-runsc-in-builds",
                      ]
                  ] + [machine.succeed(k + "-n woodpecker-system get pods -o jsonpath='{.items[*].metadata.uid}'")]
              before = identities()
              machine.succeed("bash /etc/handoff/scripts/lib/retire-flux-bootstrap.sh")
              machine.fail(k + "get namespace/flux-pilot")
              machine.fail(flux + "get serviceaccount/nixos")
              machine.fail(flux + "get kustomization/nixos")
              machine.succeed(check)
              machine.succeed("""
                  cd /var/lib/rancher/k3s/server/manifests
                  jq '.items = .items[0:2]' /run/proof/root.json > /run/proof/source.json
                  ln -s /run/proof/source.json flux-root.yaml
                  ln -s ${tree}/bootstrap/erebonia/infrastructure.yaml flux-infrastructure.yaml
              """)
              for name in ["infrastructure", "ci-workloads", "kyverno", "build-policies", "woodpecker-agent"]:
                  machine.wait_until_succeeds(flux + "wait --for=condition=Ready kustomization/" + name + " --timeout=10s", timeout=180)
              machine.succeed(flux + "get kustomization/woodpecker-agent -o json | jq -e '.metadata.labels[\"kustomize.toolkit.fluxcd.io/name\"] == \"ci-workloads\"'")
              machine.fail(k + "-n kube-system get addon/flux-woodpecker-agent-root")
              assert before == identities()
              machine.succeed(check)
              attack = k + "-n woodpecker-builds --as=system:serviceaccount:flux-system:publish-woodpecker-agent patch rolebinding/woodpecker-agent --dry-run=server --type=merge -p "
              result = machine.fail(attack + shlex.quote(json.dumps({"subjects": [
                  {"kind": "ServiceAccount", "namespace": "flux-system", "name": "publish-woodpecker-agent"}
              ]})) + " 2>&1")
              assert "scope-publisher-bindings" in result, result
          machine.succeed("touch /tmp/release-workflow")
          machine.wait_until_succeeds(builds + "get pod wp-prepare -o jsonpath='{.status.phase}' | grep -x Running", timeout=180)
          pod = json.loads(machine.succeed(builds + "get pod wp-prepare -o json"))
          spec = pod["spec"]
          init, = spec["initContainers"]
          assert init["image"] == machine.succeed("cat ${refs.workspaceInit}").strip() and init["imagePullPolicy"] == "Never", init
          assert pod["status"]["initContainerStatuses"][0]["state"]["terminated"]["exitCode"] == 0
          assert spec["serviceAccountName"] == "woodpecker-build-step" and spec["runtimeClassName"] == "runsc"
          assert spec["containers"][0]["resources"]["limits"] == {"cpu": "250m", "memory": "256Mi", "ephemeral-storage": "256Mi"}
          pvc = json.loads(machine.succeed(builds + "get pvc workspace -o json"))
          assert pvc["status"]["phase"] == "Bound" and pvc["spec"]["resources"]["requests"]["storage"] == "10G"
          pv = json.loads(machine.succeed(k + "get pv " + pvc["spec"]["volumeName"] + " -o json"))
          directory = shlex.quote(pv["spec"]["local"]["path"])
          machine.succeed("test -d " + directory)
          machine.wait_until_succeeds("test -f /tmp/workflow-result", timeout=160)
          machine.succeed("grep -x success /tmp/workflow-result && grep workspace-verified /tmp/rpc.log")
          machine.wait_until_succeeds(builds + "get pods,pvc,svc -o json | ${pkgs.jq}/bin/jq -e '.items == []'", timeout=90)
          machine.wait_until_succeeds(k + "get pv -o json | ${pkgs.jq}/bin/jq -e '.items == []'", timeout=90)
          machine.succeed("test ! -e " + directory)
          machine.wait_until_succeeds(check, timeout=60)

          def reject(rule, **changes):
              probe = copy.deepcopy(spec)
              probe.pop("nodeName", None)
              if "image" in changes:
                  probe["containers"][0]["image"] = changes.pop("image")
              probe.update(changes)
              obj = {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "denied"}, "spec": probe}
              output = machine.fail("echo " + shlex.quote(json.dumps(obj)) + " | " + builds +
                                    "--as=system:serviceaccount:woodpecker-system:woodpecker-agent create --dry-run=server -f - 2>&1")
              print(output)
              assert 'admission webhook "validate.kyverno.svc-fail" denied' in output and rule in output, output

          reject("require-build-identity", serviceAccountName="default")
          reject("require-build-identity", automountServiceAccountToken=True)
          token = {"name": "token", "projected": {"sources": [{"serviceAccountToken": {"path": "token"}}]}}
          reject("require-build-identity", volumes=spec["volumes"] + [token])
          reject("require-runsc", runtimeClassName="runc-kvm")
          reject("validate-registry", image="localhost/unapproved:latest")
          # Fail the first changed import before publication. The old alias,
          # source and policy must stay available without another download.
          first = machine.succeed("cat ${remote}/revision").strip()
          second = machine.succeed("cat ${remote}/second").strip()
          old = machine.succeed("cat ${refs.dotfilesCiNix}").strip()
          new = machine.succeed("cat ${nextRef}").strip()
          assert old != new and first != second
          registry = k + "get clusterpolicy restrict-image-registry-in-builds -o json "
          def selected(rev, image):
              return registry + "| jq -e --arg image " + image + " '.metadata.labels.fixture " + (
                  "== \"second\"" if rev == second else "== null"
              ) + " and (.spec.rules[0].validate.foreach[0].deny.conditions.all[0].value | index($image) != null)'"

          machine.succeed(selected(first, old))
          machine.fail("""
              k3s() {
                if [[ "$*" == "ctr -n k8s.io images import -" ]]; then
                  head -c 100 | command k3s "$@"
                else
                  command k3s "$@"
                fi
              }
              export -f k3s
              bash /etc/second
          """)
          machine.succeed("k3s crictl inspecti " + old + " >/dev/null")
          machine.succeed(selected(first, old))
          machine.fail(flux + "get gitrepository/ci-" + second)
          machine.succeed("systemctl stop nginx")
          machine.succeed("bash /etc/second")
          machine.wait_until_succeeds(flux + "get gitrepository/ci-" + second +
              " -o json | jq -e 'any(.status.conditions[]?; .type==\"Ready\" and .status==\"False\")'", timeout=120)
          machine.succeed(selected(first, old))
          machine.succeed("systemctl start nginx")
          machine.succeed(flux + "annotate gitrepository/ci-" + second + " reconcile.fluxcd.io/requestedAt=retry")
          machine.wait_until_succeeds(selected(second, new), timeout=240)
          machine.succeed("bash /etc/stage")
          machine.wait_until_succeeds(selected(first, old), timeout=240)
          machine.succeed(check)
      finally:
          for cmd in ["cat /tmp/rpc.log", k + "get kustomization,gitrepository,helmrepository,helmrelease,helmcharts.source.toolkit.fluxcd.io -A", k + "-n flux-system logs deploy/kustomize-controller --tail=12", k + "get pods -A", k + "get clusterpolicies", k + "-n woodpecker-system logs deploy/woodpecker-agent --tail=30 --pod-running-timeout=2s", builds + "get events", k + "-n kyverno get events"]:
              print(machine.execute(cmd))
    '';
  }
