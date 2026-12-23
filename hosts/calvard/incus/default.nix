{
  # Wait for the lower device before Incus restores autostart VMs.
  systemd.services.incus = let
    device = "sys-subsystem-net-devices-${(import ../carriers.nix).edith.parent}.device";
  in {
    after = [device];
    requires = [device];
  };

  common.incus = {
    enable = true;
    guestDir = ./guests;
  };

  # Preseed via NixOS built-in — storage pool and profiles
  virtualisation.incus.preseed = {
    storage_pools = [
      {
        name = "default";
        driver = "btrfs";
        config.source = "/var/lib/incus/storage-pools/default";
      }
    ];

    profiles = [
      {
        name = "dev";
        description = "Development VM profile";
        config = {
          "limits.cpu" = "4";
          "limits.memory" = "8GB";
          "security.privileged" = "false";
        };
        devices = {
          root = {
            path = "/";
            pool = "default";
            type = "disk";
            size = "50GB";
          };
        };
      }
    ];
  };
}
