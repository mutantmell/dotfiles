{config, ...}: let
  inherit (config.common.impermanence) persistDir;
  mount = "etc-rancher-node.mount";
in {
  environment.persistence.${persistDir}.directories = [
    {
      directory = "/etc/rancher/node";
      mode = "0700";
    }
  ];

  # Keep the node password paired with the hash in the persistent datastore.
  systemd.services.k3s = {
    requires = [mount];
    after = [mount];
  };
}
