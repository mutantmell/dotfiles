{
  pkgs,
  manifests,
}: let
  # Exercise the real CA plugin and both dockerTools output formats without
  # building an entire KubeVirt disk or the CI toolchain for every VM test.
  images =
    (import ../hosts/erebonia/k3s/woodpecker-images.nix {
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
  inherit (import ./local-images.nix {inherit pkgs images;}) refs;
  preload = pkgs.writeShellScript "test-preload" ''
    set -euo pipefail
    ${import ./preload.nix {inherit pkgs images;}}
  '';
in
  pkgs.testers.runNixOSTest {
    name = "woodpecker-preloads";
    nodes.machine = {
      imports = [../tests/lib/test-minimal-base.nix ../hosts/erebonia/k3s/runtimes.nix];
      systemd.tmpfiles.rules = ["L+ /var/lib/rancher/k3s - - - - /persist/k3s"];
      virtualisation.memorySize = 3072;
      virtualisation.cores = 2;
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        images = [pkgs.mmell.k3s.airgap-images];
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
      # Host activation can re-import an existing archive.
      machine.succeed("${preload}")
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
              assert rejection in output, output
          else:
              machine.succeed(command)

      # Hold two unscheduled pods without generating real load.
      spec.pop("nodeName")
      spec["nodeSelector"] = {"unavailable": "true"}
      for key, excessive in [("cpu", "251m"), ("memory", "257Mi"), ("ephemeral-storage", "257Mi")]:
          resources["limits"][key] = excessive
          create("Pod", "oversize", spec, "maximum " + key)
          del resources["limits"][key]
      create("Pod", "privileged", dict(spec, hostNetwork=True), "violates PodSecurity")
      create("Pod", "first", spec)
      create("Pod", "second", spec)
      create("Pod", "third", spec, "exceeded quota")
      machine.succeed(kubectl + "delete pods first second --wait=true")

      def claim(size):
          return {"accessModes": ["ReadWriteOnce"], "resources": {"requests": {"storage": size}}}

      create("PersistentVolumeClaim", "oversize", claim("11G"), "maximum storage")
      create("PersistentVolumeClaim", "first", claim("10G"))
      create("PersistentVolumeClaim", "second", claim("1G"), "exceeded quota")
      machine.succeed(kubectl + "delete pvc first --wait=true")
      machine.wait_until_succeeds(kubectl + "get quota builds -o jsonpath='{.status.used.pods},{.status.used.persistentvolumeclaims}' | grep -x 0,0")
    '';
  }
