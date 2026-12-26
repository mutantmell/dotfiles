{pkgs}: let
  inherit (import ../lib/flux-images.nix {inherit pkgs;}) fixtures;
  selection = version: import ./flux-selection.nix {inherit pkgs version;};
in
  pkgs.testers.runNixOSTest {
    name = "flux-generation";
    nodes.machine = {lib, ...}: {
      imports = [
        ../lib/test-minimal-base.nix
        (import ../../hosts/erebonia/k3s/flux.nix {inherit pkgs;})
      ];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 10240;
        useBootLoader = true;
      };
      boot.growPartition = true;
      virtualisation.fileSystems."/".autoResize = true;
      boot.loader.grub.enable = true;
      boot.loader.timeout = 1;
      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
        images = [pkgs.mmell.k3s.airgap-images] ++ fixtures;
      };
      environment.systemPackages = [pkgs.jq pkgs.python3];
      environment.etc."proof".source = lib.mkDefault (selection "a");
      systemd.services.proof-registry = {
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          StateDirectory = "registry";
          WorkingDirectory = "/var/lib/registry";
          DynamicUser = true;
          ExecStart = "${pkgs.python3}/bin/python ${./flux-registry.py}";
        };
      };
      specialisation.b.configuration.environment.etc."proof".source = selection "b";
    };
    testScript = builtins.readFile ./flux-generation.py;
  }
