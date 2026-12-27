{
  pkgs,
  k3s,
}: let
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
  # Route only the agent's coordinator connection to the VM fixture.
  manifests = k3s.manifests.woodpecker-ci.content;
  scheduler = builtins.head (builtins.filter (item: item.kind == "Deployment") manifests);
  fixtureContainer = container:
    container
    // {
      env =
        map (entry:
          if entry.name == "WOODPECKER_SERVER"
          then entry // {value = "192.0.2.1:9000";}
          else entry)
        container.env;
    };
  deployment = pkgs.writeText "scheduler.json" (builtins.toJSON (pkgs.lib.recursiveUpdate scheduler {
    spec.template.spec.containers = map fixtureContainer scheduler.spec.template.spec.containers;
  }));
  chart = k3s.autoDeployCharts.kyverno;
in
  pkgs.testers.runNixOSTest {
    name = "woodpecker-integration";
    nodes.machine = {config, ...}: {
      imports = [../lib/test-minimal-base.nix ../../hosts/erebonia/k3s/runtimes.nix];
      systemd.tmpfiles.rules = ["L+ /var/lib/rancher/k3s - - - - /persist/k3s"];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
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
        charts.kyverno = chart.package;
        manifests.kyverno.source = chart.source;
        manifests.woodpecker-ci.content = builtins.filter (item: item.kind != "Deployment") manifests;
      };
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
          machine.wait_until_succeeds(k + "apply -f ${k3s.manifests.kyverno-builds-policies.source}", timeout=120)
          machine.succeed(k + "wait --for=condition=Ready clusterpolicies " + policies + " --timeout=120s")
          machine.succeed("ip addr add 192.0.2.1/32 dev lo")
          machine.succeed("${python}/bin/python -u ${coordinator}/server.py ${refs.dotfilesCiNix} >/tmp/rpc.log 2>&1 &")
          machine.succeed(k + "-n woodpecker-system create secret generic woodpecker-agent-secret --from-literal=WOODPECKER_AGENT_SECRET=test-only")
          machine.succeed(k + "create -f ${deployment}")
          check = "PATH=${pkgs.jq}/bin:$PATH bash ${../../scripts/check-woodpecker-admission.sh}"
          machine.succeed(check)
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
      finally:
          for cmd in ["cat /tmp/rpc.log", k + "get pods -A", k + "get clusterpolicies", k + "-n woodpecker-system logs deploy/woodpecker-agent --tail=30 --pod-running-timeout=2s", builds + "get events", k + "-n kyverno get events"]:
              print(machine.execute(cmd))
    '';
  }
