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
  preload = pkgs.writeShellScript "test-preload" ''
    set -euo pipefail
    ${import ./preload.nix {inherit pkgs images;}}
  '';
in
  pkgs.testers.runNixOSTest {
    name = "woodpecker-preloads";
    nodes.machine = {
      imports = [../tests/lib/test-minimal-base.nix];
      virtualisation.memorySize = 3072;
      virtualisation.cores = 2;
      services.k3s = {
        enable = true;
        package = pkgs.k3s_1_36;
        extraFlags = ["--disable=traefik,servicelb,coredns,metrics-server,local-storage"];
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
    '';
  }
