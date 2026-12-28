{
  pkgs,
  manifests,
}: let
  # The VM omits the live scheduler. Check its rendered settings here.
  scheduler =
    (pkgs.lib.findSingle
      (item: item.kind == "Deployment" && item.metadata.name == "woodpecker-agent")
      (throw "Missing Woodpecker agent Deployment")
      (throw "Multiple Woodpecker agent Deployments")
      manifests).spec;
  agent = builtins.head scheduler.template.spec.containers;
  slots = builtins.filter (entry: entry.name == "WOODPECKER_MAX_WORKFLOWS") agent.env;

  # Exercise the real CA plugin and both dockerTools output formats without
  # building an entire KubeVirt disk or the CI toolchain for every VM test.
  images =
    (import ../../hosts/erebonia/k3s/woodpecker-images.nix {
      inherit pkgs;
      nixpkgs = null;
    })
    // {
      dotfilesCiNix = pkgs.dockerTools.buildLayeredImage {
        name = "localhost/dotfiles-ci-nix";
        tag = pkgs.mmell.lib.data.cluster.localTags.ci;
        contents = [pkgs.hello];
      };
      ciWorker = pkgs.dockerTools.streamLayeredImage {
        name = "localhost/ci-worker-base";
        tag = "latest";
        contents = [pkgs.busybox];
      };
    };
  inherit (import ../../lib/common/cluster/local-images {inherit pkgs images;}) refs;
  preload = pkgs.writeShellScript "test-preload" ''
    set -euo pipefail
    ${import ../../lib/common/cluster/local-images/preload.nix {inherit pkgs images;}}
  '';
in
  pkgs.testers.runNixOSTest {
    name = "woodpecker-preloads";
    nodes.machine = {config, ...}: {
      imports = [../lib/test-minimal-base.nix ../../hosts/erebonia/k3s/runtimes.nix];
      systemd.tmpfiles.rules = ["L+ /var/lib/rancher/k3s - - - - /persist/k3s"];
      assertions = [
        {
          assertion = scheduler.replicas == 1 && scheduler.strategy == {type = "Recreate";};
          message = "Woodpecker must replace its single scheduler with Recreate";
        }
        {
          assertion = agent.name == "agent" && map (entry: entry.value) slots == ["1"];
          message = "The Kubernetes scheduler must run one workflow at a time";
        }
      ];
      virtualisation.memorySize = 3072;
      virtualisation.cores = 2;
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        images = [config.services.k3s.package.airgap-images];
        # Exercise the actual namespace, limits and RBAC without starting an agent.
        manifests.woodpecker-ci.content = builtins.filter (item: item.kind != "Deployment") manifests;
        disable = ["traefik" "servicelb" "coredns" "metrics-server" "local-storage"];
      };
    };
    testScript = ''
      import json
      import shlex

      machine.start()
      machine.wait_until_succeeds("k3s crictl images", timeout=120)
      # Simulate a pull that cached a gzip equivalent of the agent's empty tar layer.
      machine.succeed("""
        set -euo pipefail
        head -c 1024 /dev/zero > /tmp/empty.tar
        gzip -nc /tmp/empty.tar > /tmp/empty.gz
        raw=$(sha256sum /tmp/empty.tar | cut -d ' ' -f1)
        gz=$(sha256sum /tmp/empty.gz | cut -d ' ' -f1)
        k3s ctr -n k8s.io content ingest --expected-digest sha256:$gz empty < /tmp/empty.gz
        k3s ctr -n k8s.io content label sha256:$gz containerd.io/uncompressed=sha256:$raw containerd.io/gc.root=1
      """)
      machine.succeed("${preload}")
      # Repeated activation skips every stream, including the worker disk.
      cached = machine.succeed("${preload}")
      assert cached.count("Already present: ") == 6 and "Importing: " not in cached, cached
      # A stale latest tag must not hide a changed worker image.
      machine.succeed("k3s ctr -n k8s.io images tag --force $(cat ${refs.workspaceInit}) localhost/ci-worker-base:latest")
      repaired = machine.succeed("${preload}")
      assert repaired.count("Importing: ") == 1 and "Importing: localhost/ci-worker-base@" in repaired, repaired
      machine.succeed("k3s ctr -n k8s.io images rm $(cat ${refs.ciWorker})")
      restored = machine.succeed("${preload}")
      assert restored.count("Importing: ") == 1 and "Importing: localhost/ci-worker-base@" in restored, restored
      # Match Woodpecker 3.15's args-only init and tight limits. The streamed
      # worker fixture supplies a shell for the subsequent non-root write.
      machine.wait_until_succeeds("k3s kubectl get runtimeclass runsc")
      kubectl = "k3s kubectl -n woodpecker-builds "
      machine.wait_until_succeeds(kubectl + "get sa woodpecker-build-step")
      machine.wait_until_succeeds(kubectl + "get limits build-step")
      machine.wait_until_succeeds(kubectl + "get quota builds -o jsonpath='{.status.hard.pods}' | grep -x 2")
      agent = kubectl + "--as=system:serviceaccount:woodpecker-system:woodpecker-agent "
      step = kubectl + "--as=system:serviceaccount:woodpecker-builds:woodpecker-build-step "
      for action in ["create pods", "get secrets", "create persistentvolumeclaims"]:
          machine.succeed(agent + "auth can-i " + action)
          assert machine.fail(step + "auth can-i " + action).strip() == "no"
      assert machine.fail(agent + "auth can-i update resourcequotas").strip() == "no"
      assert machine.fail(agent + "auth can-i get secrets -n woodpecker-system").strip() == "no"

      # Single-stack flannel, as on Erebonia. Give a simulated upstream
      # the Forgejo and management addresses on an isolated veth pair.
      machine.succeed("""
        set -eu
        ip netns add upstream
        ip link add probe type veth peer name peer netns upstream
        ip addr add 192.0.2.1/30 dev probe
        ip link set probe up
        ip -n upstream addr add 192.0.2.2/30 dev peer
        ip -n upstream link set peer up
        ip -n upstream route add default via 192.0.2.1
        for address in 10.97.50.53 10.97.11.1; do
          ip -n upstream addr add "$address/32" dev peer
          ip route add "$address/32" via 192.0.2.2
        done
        for port in 443 22; do
          ip netns exec upstream ${pkgs.socat}/bin/socat TCP4-LISTEN:$port,reuseaddr,fork EXEC:${pkgs.coreutils}/bin/cat >/dev/null 2>&1 &
        done
      """)
      for endpoint in ["10.97.50.53 443", "10.97.50.53 22", "10.97.11.1 443"]:
          machine.wait_until_succeeds("${pkgs.netcat-openbsd}/bin/nc -z -w 2 " + endpoint, timeout=20)
      machine.succeed("""
        k3s kubectl -n woodpecker-builds create -f - <<EOF
      apiVersion: v1
      kind: Pod
      metadata:
        name: workspace
      spec:
        serviceAccountName: woodpecker-build-step
        runtimeClassName: runsc
        restartPolicy: Never
        securityContext: {runAsNonRoot: true, runAsUser: 1000, runAsGroup: 1000, fsGroup: 1000, seccompProfile: {type: RuntimeDefault}}
        volumes:
        - name: workspace
          emptyDir: {}
        initContainers:
        - name: init-clone
          image: $(cat ${refs.workspaceInit})
          imagePullPolicy: Never
          args: [mkdir, -p, /woodpecker/src]
          resources:
            limits: {cpu: 5m, memory: 5Mi}
          securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
          volumeMounts:
          - {name: workspace, mountPath: /woodpecker}
        containers:
        - name: build
          image: $(cat ${refs.ciWorker})
          imagePullPolicy: Never
          command:
          - /bin/sh
          - -ec
          - |
            id -u | grep -x 1000
            test ! -e /var/run/secrets/kubernetes.io/serviceaccount/token
            echo ok > /woodpecker/src/probe
            nc -z -w 5 10.97.50.53 443
            if nc -z -w 3 10.97.50.53 22; then exit 1; fi
            if nc -z -w 3 10.97.11.1 443; then exit 1; fi
          securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
          volumeMounts:
          - {name: workspace, mountPath: /woodpecker}
      EOF
      """)
      try:
          machine.succeed(kubectl + "wait --for=jsonpath='{.status.phase}'=Succeeded pod/workspace --timeout=120s")
      finally:
          print(machine.execute(kubectl + "describe pod workspace"))
          print(machine.execute(kubectl + "logs workspace -c build"))

      spec = json.loads(machine.succeed(kubectl + "get pod workspace -o json"))["spec"]
      resources = spec["containers"][0]["resources"]
      assert resources["limits"] == {"cpu": "250m", "memory": "256Mi", "ephemeral-storage": "256Mi"}, resources
      assert resources["requests"] == {"cpu": "50m", "memory": "64Mi", "ephemeral-storage": "16Mi"}, resources
      assert spec["initContainers"][0]["resources"]["limits"]["memory"] == "5Mi"
      machine.succeed(kubectl + "delete pod workspace")

      def create(kind, name, spec, rejection=None):
          obj = {"apiVersion": "v1", "kind": kind, "metadata": {"name": name}, "spec": spec}
          command = "echo " + shlex.quote(json.dumps(obj)) + " | " + agent + "create -f - 2>&1"
          if rejection:
              output = machine.fail(command)
              print(output)
              assert rejection in output, output
          else:
              machine.succeed(command)

      # Pending pods exercise admission without generating load. Drop the
      # defaulted init so its storage limit cannot raise a small pod's total.
      spec.pop("nodeName")
      spec.pop("initContainers")
      spec["nodeSelector"] = {"unavailable": "true"}
      small = resources["requests"]

      def pod(limits, count=1):
          template = spec["containers"][0]
          return dict(spec, containers=[
              dict(template, name=f"step-{i}", resources={"requests": small, "limits": limits})
              for i in range(count)
          ])

      # A single over-limit container must trip its own rule even when the
      # pod rule also fires. Two legal containers isolate the pod rule.
      for key, excessive, half_plus in [
          ("cpu", "251m", "126m"),
          ("memory", "257Mi", "129Mi"),
          ("ephemeral-storage", "257Mi", "129Mi"),
      ]:
          create("Pod", "oversize", pod({**small, key: excessive}), f"maximum {key} usage per Container")
          create("Pod", "combined", pod({**small, key: half_plus}, 2), f"maximum {key} usage per Pod")
      create("Pod", "privileged", dict(pod(small), hostNetwork=True), "violates PodSecurity")

      def claim(size):
          return {"accessModes": ["ReadWriteOnce"], "resources": {"requests": {"storage": size}}}

      def cleanup():
          machine.succeed(kubectl + "delete pods first second --wait=true")
          machine.succeed(kubectl + "delete pvc first --wait=true")
          machine.wait_until_succeeds(kubectl + "get quota builds -o jsonpath='{.status.used.pods},{.status.used.persistentvolumeclaims}' | grep -x 0,0")

      # All three small pods and both claims would fit the aggregate budgets.
      create("Pod", "first", pod(small))
      create("Pod", "second", pod(small))
      create("Pod", "third", pod(small), "exceeded quota: builds, requested: pods=1")
      create("PersistentVolumeClaim", "oversize", claim("11G"), "maximum storage usage per PersistentVolumeClaim")
      create("PersistentVolumeClaim", "first", claim("1G"))
      create("PersistentVolumeClaim", "second", claim("1G"), "exceeded quota: builds, requested: persistentvolumeclaims=1")
      cleanup()

      # Production object counts make the aggregate limits unreachable on
      # their own. Relax only counts in this disposable cluster and exceed
      # each aggregate separately with individually legal objects.
      patch = {"spec": {"hard": {"pods": "3", "persistentvolumeclaims": "2"}}}
      machine.succeed(kubectl + "patch quota builds --type merge -p " + shlex.quote(json.dumps(patch)))
      machine.wait_until_succeeds(kubectl + "get quota builds -o jsonpath='{.status.hard.pods},{.status.hard.persistentvolumeclaims}' | grep -x 3,2")
      medium = {"cpu": "200m", "memory": "200Mi", "ephemeral-storage": "200Mi"}
      create("Pod", "first", pod(medium))
      create("Pod", "second", pod(medium))
      for key, extra in [("cpu", "125m"), ("memory", "128Mi"), ("ephemeral-storage", "128Mi")]:
          create("Pod", "third", pod({**small, key: extra}), f"exceeded quota: builds, requested: limits.{key}=")
      create("PersistentVolumeClaim", "first", claim("9G"))
      create("PersistentVolumeClaim", "second", claim("2G"), "exceeded quota: builds, requested: requests.storage=")
      cleanup()
    '';
  }
