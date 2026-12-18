_: {
  config.sops = {
    defaultSopsFile = ./secrets/secrets.yaml;
    age.keyFile = "/persist/var/lib/sops-nix/key.txt";
    secrets = {
      "dyndns-host-domain" = {};
      "dyndns-host-password" = {};
      "dyndns-host-name" = {};
    };
  };
}
