{pkgs}: let
  inherit (builtins.fromJSON (builtins.readFile ../../lib/common/data/flux-releases.json)) previous current;
  bootstrap = release: import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs release;};
  old = bootstrap previous;
  new = bootstrap current;
in
  pkgs.testers.runNixOSTest {
    name = "flux-upgrade";
    nodes.machine = {config, ...}: let
      first = config.specialisation != {};
      chartOnly = builtins.elem "chart" config.system.nixos.tags;
      selected =
        if first || chartOnly
        then old
        else new;
      settings = selected.bootstrapModule.services.flux.operator;
    in {
      imports = [../lib/test-minimal-base.nix ../../modules/flux];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 10240;
        useBootLoader = true;
        fileSystems."/".autoResize = true;
      };
      boot.growPartition = true;
      boot.loader.grub.enable = true;
      boot.loader.timeout = 1;
      specialisation.chart.configuration.system.nixos.tags = ["chart"];
      specialisation.current.configuration = {};
      # Break only the post-switch verifier. The control plane stays usable.
      specialisation.offline.configuration = {
        services.flux.verify.timeoutSeconds = 5;
        systemd.services.flux-verify.environment.KUBECONFIG = pkgs.lib.mkForce "/dev/null";
      };
      services.flux.verify.intervalSeconds = 2;
      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        images = [config.services.k3s.package.airgap-images] ++ selected.archives;
        disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
      };
      services.flux.operator =
        settings
        // pkgs.lib.optionalAttrs chartOnly {
          inherit (new.bootstrapModule.services.flux.operator) chart;
        };
      environment.systemPackages = [pkgs.jq];
    };
    testScript =
      ''
        import time
        from datetime import timedelta
        ${builtins.readFile ./flux-upgrade-probe.py}
        previous = json.loads('${builtins.toJSON previous}')
        current = json.loads('${builtins.toJSON current}')
      ''
      + builtins.readFile ./flux-upgrade.py;
  }
