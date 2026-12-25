{pkgs}: let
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
        disable = ["traefik" "servicelb" "coredns" "metrics-server" "local-storage"];
      };
    };
    testScript = ''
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
      machine.wait_until_succeeds("k3s kubectl get sa default")
      machine.succeed("""
        k3s kubectl create -f - <<EOF
      apiVersion: v1
      kind: Pod
      metadata:
        name: workspace
      spec:
        runtimeClassName: runsc
        restartPolicy: Never
        securityContext: {runAsNonRoot: true, runAsUser: 1000, runAsGroup: 1000, fsGroup: 1000}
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
          command: [/bin/sh, -ec, 'id -u | grep -x 1000 && echo ok > /woodpecker/src/probe']
          volumeMounts:
          - {name: workspace, mountPath: /woodpecker}
      EOF
      """)
      try:
          machine.succeed("k3s kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/workspace --timeout=120s")
      finally:
          print(machine.execute("k3s kubectl describe pod workspace"))
    '';
  }
