{config, ...}: let
  inherit (config.common.impermanence) persistDir;
  nodeDir = "/etc/rancher/node";
in {
  environment.persistence.${persistDir}.directories = [
    {
      directory = nodeDir;
      mode = "0700";
    }
  ];

  # Keep the node password paired with the hash in the persistent datastore.
  systemd.services.k3s.unitConfig.RequiresMountsFor = [
    nodeDir
    "${persistDir}/k3s"
  ];
}
