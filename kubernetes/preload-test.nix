{pkgs}: let
  inherit (pkgs.mmell.lib.data.cluster) woodpecker;
  images = builtins.mapAttrs (_: pkgs.dockerTools.pullImage) woodpecker;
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
      machine.succeed("${preload}")
      # Host activation can re-import an existing archive.
      machine.succeed("${preload}")
    '';
  }
