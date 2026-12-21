_: {
  # Keep the daemon, bridge settings and persistent state for live inventory
  # and cleanup (#260). With no managed guests, no ensure/update units run.
  common.incus.enable = true;
  incus-manager.enable = true;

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
          "limits.memory" = "4GB";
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
