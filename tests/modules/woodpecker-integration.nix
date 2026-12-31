{pkgs}: let
  inherit (pkgs) lib;
  ciArchives =
    (import ../../hosts/erebonia/k3s/woodpecker-images.nix {
      inherit pkgs;
      nixpkgs = null;
    })
    // {
      # The cluster artifact also expects a KubeVirt disk.
      ciWorker = pkgs.dockerTools.streamLayeredImage {
        name = "localhost/ci-worker-base";
        tag = "latest";
        contents = [pkgs.hello];
      };
    };
  inherit (import ../../hosts/erebonia/k3s/registry-images.nix {
    inherit pkgs;
    archives = ciArchives;
  }) images repositories;
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
  agentTag = pkgs.mmell.lib.data.cluster.woodpecker.agent.finalImageTag;
  # Generate exactly the RPC contract spoken by the pinned agent.
  protocol = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/woodpecker-ci/woodpecker/${agentTag}/rpc/proto/woodpecker.proto";
    hash = "sha256-ybE1dnxGo73vimL5ryQxwfTVRTNTPhwFc/4Y+d0Rzwg=";
  };
  python = pkgs.python3.withPackages (p: [p.grpcio p.grpcio-tools]);
  coordinator = pkgs.runCommand "woodpecker-test-coordinator" {} ''
    mkdir "$out"
    cp ${protocol} woodpecker.proto
    ${python}/bin/python -m grpc_tools.protoc -I. --python_out="$out" --grpc_python_out="$out" woodpecker.proto
    cp ${./woodpecker-coordinator.py} "$out/server.py"
  '';
  resolved = import ../../hosts/erebonia/k3s/cluster-tree.nix {inherit pkgs images;};
  # Independent registry outside the two configured listeners. No k3s
  # credentials, mirror or routing entry for this origin.
  outside = import ../../lib/common/cluster/static-oci/image.nix {
    inherit pkgs;
    registry = "127.0.0.1:5002";
    repository = "outside.v1";
    sourceTag = "localhost/outside:v1";
    archive = pkgs.dockerTools.buildImage {
      name = "localhost/outside";
      tag = "v1";
      copyToRoot = pkgs.writeTextDir "marker" "outside";
    };
  };
  tree = pkgs.runCommand "ci-fixture" {nativeBuildInputs = [pkgs.yq-go];} ''
    cp -r ${resolved} "$out"
    cd "$out"
    chmod -R u+w hosts
    # Exercise the Kubernetes backend without the separate KubeVirt worker.
    infra=hosts/erebonia/kubernetes/infrastructure
    yq -i '.resources = ["platform.yaml", "runtimeclasses.yaml", "ci-workloads.yaml", "publisher-bindings.yaml", "retirement.yaml"]' "$infra/kustomization.yaml"
    yq -i '.resources = ["build-admission.yaml", "woodpecker-agent-root.yaml"]' "$infra/ci/kustomization.yaml"
    root=hosts/erebonia/kubernetes/workloads
    # Exercise adoption with synthetic data. The flux-sops VM covers PQ
    # decryption separately, without making any test key a store input.
    yq -i 'del(.spec.decryption)' "$infra/ci/woodpecker-agent-root.yaml"
    yq -i 'del(.sops) | .stringData.WOODPECKER_AGENT_SECRET = "test-only"' "$root/woodpecker-agent/secrets/agent.sops.yaml"
    # The local RPC server keeps the VM offline.
    sed -i 's/saint-arkh.internal/192.0.2.1/' "$root/woodpecker-agent/agent.yaml"
  '';
  bundle = import ../../lib/common/cluster/static-oci/bundle.nix {
    inherit pkgs tree;
  };
in
  pkgs.testers.runNixOSTest {
    name = "woodpecker-integration";
    nodes.machine = {config, ...}: {
      imports = [
        ../lib/test-minimal-base.nix
        ../../hosts/erebonia/k3s/runtimes.nix
        bootstrapModule
        (import ../../hosts/erebonia/k3s/registry.nix {inherit pkgs bundle repositories;})
      ];
      services.nginx.virtualHosts.outside = lib.mkMerge [
        (import ../../lib/common/cluster/static-oci {
          inherit pkgs;
          repositories.${outside.repository} = outside.layout;
        })
        {
          listen = [
            {
              addr = "127.0.0.1";
              port = 5002;
            }
          ];
        }
      ];
      # Allow creation of the pre-existing Secret before the first reconciliation.
      systemd.services.flux-oci-tls.wantedBy = lib.mkForce [];
      systemd.timers.flux-oci-tls.wantedBy = lib.mkForce [];
      environment.systemPackages = [pkgs.jq];
      environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";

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
        images = archives ++ [config.services.k3s.package.airgap-images];
      };
    };
    testScript = ''
      import copy
      import json
      import shlex

      machine.start()
      k = "k3s kubectl "
      builds = k + "-n woodpecker-builds "
      try:
          machine.wait_until_succeeds("k3s crictl images", timeout=180)
          with subtest("Unrelated registry pulls bypass the host OCI endpoint"):
              machine.wait_for_unit("nginx.service")
              ref = machine.succeed("cat ${outside.reference}").strip()
              machine.fail("k3s crictl inspecti " + ref)
              machine.succeed("k3s crictl pull " + ref, "k3s crictl inspecti " + ref)
          machine.succeed("ip addr add 192.0.2.1/32 dev lo")
          machine.succeed("${python}/bin/python -u ${coordinator}/server.py ${images.dotfilesCiNix.reference} ${images.pluginGitInternalCa.reference} ${lib.removePrefix "v" agentTag} >/tmp/rpc.log 2>&1 &")
          flux = k + "-n flux-system "
          check = "PATH=${pkgs.jq}/bin:$PATH bash ${../../scripts/check-woodpecker-admission.sh}"
          with subtest("Bootstrap the agent and policies through Flux"):
              # Reproduce the old host publisher before Flux takes ownership.
              machine.wait_until_succeeds(k + "create namespace woodpecker-system", timeout=180)
              system = k + "-n woodpecker-system "
              machine.succeed(system + "create secret generic woodpecker-agent-secret --from-literal=WOODPECKER_AGENT_SECRET=test-only --dry-run=client -o yaml | " + system + "apply -f -")
              uid = machine.succeed(system + "get secret woodpecker-agent-secret -o jsonpath='{.metadata.uid}'")
              machine.succeed("systemctl start --no-block flux-oci-tls")
              machine.wait_until_succeeds(flux + "wait --for=condition=Ready ocirepository/nixos --timeout=10s", timeout=300)
              machine.succeed(flux + "get gitrepositories -o json | jq -e '.items == []'")
              for name in ["infrastructure", "ci-workloads", "runtimeclasses", "woodpecker-agent"]:
                  machine.wait_until_succeeds(flux + "wait --for=condition=Ready kustomization/" + name + " --timeout=10s", timeout=300)
              # The CI parent owns both namespaced bindings and the publisher.
              for client, resource in ((flux, "sa"), (system, "rolebinding"), (builds, "rolebinding")):
                  denied = machine.fail(client + "delete " + resource + "/publish-woodpecker-agent --dry-run=server --wait=false 2>&1")
                  assert "protect-flux-publishers" in denied, denied
              adopted = json.loads(machine.succeed(system + "get secret woodpecker-agent-secret -o json"))
              assert adopted["metadata"]["uid"] == uid
              assert adopted["metadata"]["labels"]["kustomize.toolkit.fluxcd.io/name"] == "woodpecker-agent"
              assert adopted["data"] == {"WOODPECKER_AGENT_SECRET": "dGVzdC1vbmx5"}
              machine.succeed(flux + "get kustomization/woodpecker-agent -o json | jq -e '.metadata.labels[\"kustomize.toolkit.fluxcd.io/name\"] == \"ci-workloads\"'")
              machine.fail(k + "get crd clusterpolicies.kyverno.io")
              for identity in ("flux-system:publish-woodpecker-agent", "woodpecker-system:woodpecker-agent"):
                  for kind in ("validatingadmissionpolicy", "mutatingadmissionpolicy"):
                      for resource in (kind, kind + "binding"):
                          cmd = k + "auth can-i patch " + resource + " --as=system:serviceaccount:" + identity
                          assert machine.fail(cmd).strip().splitlines()[-1] == "no"
              for identity in ("woodpecker-system:woodpecker-agent", "woodpecker-builds:woodpecker-build-step"):
                  for resource in ("deployments", "replicasets", "daemonsets", "statefulsets", "replicationcontrollers", "jobs", "cronjobs"):
                      cmd = builds + "auth can-i create " + resource + " --as=system:serviceaccount:" + identity
                      assert machine.fail(cmd).strip().splitlines()[-1] == "no"
              other = {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "unrelated"}, "spec": {
                  "initContainers": [{"name": "init-other", "image": "busybox:stable-musl", "imagePullPolicy": "Always"}],
                  "containers": [{"name": "outside", "image": "example.invalid/unapproved:latest"}],
              }}
              elsewhere = json.loads(machine.succeed("echo " + shlex.quote(json.dumps(other)) + " | " + k +
                                                   "-n default create --dry-run=server -f - -o json"))
              assert elsewhere["spec"]["initContainers"][0]["image"] == "busybox:stable-musl"
              machine.wait_until_succeeds(check, timeout=120)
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
          assert init["image"] == machine.succeed("cat ${images.workspaceInit.reference}").strip() and init["imagePullPolicy"] == "IfNotPresent", init
          assert spec["containers"][0]["image"] == machine.succeed("cat ${images.dotfilesCiNix.reference}").strip()
          assert pod["status"]["initContainerStatuses"][0]["state"]["terminated"]["exitCode"] == 0
          assert spec["serviceAccountName"] == "woodpecker-build-step" and spec["runtimeClassName"] == "runsc"
          assert spec["containers"][0]["resources"]["limits"] == {"cpu": "250m", "memory": "256Mi", "ephemeral-storage": "256Mi"}
          # The agent cannot update pods or attach ephemeral containers.
          # Exercise both admission paths as the VM administrator.
          ephemeral = {"name": "debug", "image": "localhost/unapproved:latest",
                   "securityContext": {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}}}
          for flags, patch in [
              ("", {"containers": [{"name": spec["containers"][0]["name"], "image": ephemeral["image"]}]}),
              ("--subresource=ephemeralcontainers --type=merge ", {"ephemeralContainers": [ephemeral]}),
          ]:
              result = machine.fail(builds + "patch pod wp-prepare --dry-run=server " + flags +
                                    "-p " + shlex.quote(json.dumps({"spec": patch})) + " 2>&1")
              assert "Build pods must use approved image digests" in result, result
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
              assert "ValidatingAdmissionPolicy 'woodpecker-builds'" in output and rule in output, output

          reject("Build pods must use the tokenless", serviceAccountName="default")
          reject("Build pods must use the tokenless", automountServiceAccountToken=True)
          token = {"name": "token", "projected": {"sources": [{"serviceAccountToken": {"path": "token"}}]}}
          reject("Build pods must use the tokenless", volumes=spec["volumes"] + [token])
          reject("Build pods must use runsc", runtimeClassName="runc-kvm")
          reject("Build pods must use approved", image="localhost/unapproved:latest")
      finally:
          for cmd in ["cat /tmp/rpc.log", k + "get kustomization,ocirepository,helmrepository,helmrelease,helmcharts.source.toolkit.fluxcd.io -A", k + "-n flux-system logs deploy/kustomize-controller --tail=12", k + "get pods -A", k + "get validatingadmissionpolicy woodpecker-builds -o yaml", k + "-n woodpecker-system logs deploy/woodpecker-agent --tail=30 --pod-running-timeout=2s", builds + "get events"]:
              print(machine.execute(cmd))
    '';
  }
