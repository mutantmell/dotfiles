{
  config,
  lib,
  ...
}: let
  inherit (config.common.impermanence) persistDir;
  node = "/etc/rancher/node";
  mount = "etc-rancher-node.mount";
in {
  environment.persistence.${persistDir}.directories = [
    {
      directory = node;
      mode = "0700";
    }
  ];

  # The matching password hash lives in the datastore. On the first switch,
  # seed the backing directory before the bind mount hides the existing file.
  systemd.services.k3s-node-seed = {
    description = "Preserve the existing k3s node password before mounting node state";
    requiredBy = [mount];
    before = [mount];
    unitConfig = {
      DefaultDependencies = false;
      RequiresMountsFor = persistDir;
    };
    serviceConfig.Type = "oneshot";
    script = ''
      dest=${lib.escapeShellArg (persistDir + node)}
      if [ -f /etc/rancher/node/password ] && [ ! -e "$dest/password" ]; then
        install -m 0600 /etc/rancher/node/password "$dest/.password.tmp"
        mv -T "$dest/.password.tmp" "$dest/password"
      fi
    '';
  };
  systemd.services.k3s = {
    requires = [mount];
    after = [mount];
  };
}
