{
  pkgs,
  impermanence,
}:
pkgs.testers.runNixOSTest {
  name = "k3s-node-persistence";
  nodes.machine = {
    imports = [../lib/test-minimal-base.nix];
    fileSystems."/persist" = {
      device = "tmpfs";
      fsType = "tmpfs";
      neededForBoot = true;
    };
    specialisation.persist.configuration = {
      imports = [
        impermanence.nixosModules.impermanence
        ../../modules/common/impermanence.nix
        ../../modules/common/k3s/persistence.nix
      ];
      systemd.services.k3s = {
        wantedBy = ["multi-user.target"];
        serviceConfig.Type = "oneshot";
        script = "test -s /etc/rancher/node/password";
      };
    };
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.succeed("mkdir -p /etc/rancher/node; echo original > /etc/rancher/node/password")
    machine.succeed("install -d -m 0700 /persist/etc/rancher/node && install -m 0600 /etc/rancher/node/password /persist/etc/rancher/node/password")
    machine.succeed("/run/current-system/specialisation/persist/bin/switch-to-configuration test")
    machine.succeed("mountpoint /etc/rancher/node && grep -qx original /persist/etc/rancher/node/password")
    machine.succeed("test $(stat -c %a /etc/rancher/node/password) = 600")
    machine.succeed("echo newer > /etc/rancher/node/password")
    machine.succeed("systemctl stop etc-rancher-node.mount && systemctl start k3s")
    machine.succeed("grep -qx newer /etc/rancher/node/password")
  '';
}
