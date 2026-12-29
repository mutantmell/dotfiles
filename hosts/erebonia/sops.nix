{
  config,
  lib,
  ...
}: let
  fluxSecrets = ./secrets/flux.yaml;
in {
  sops.age.keyFile = "/persist/var/lib/sops-nix/key.txt";

  # Onboarding creates the encrypted bootstrap identity on the operator side.
  sops.secrets.flux-age-key = lib.mkIf (builtins.pathExists fluxSecrets) {
    sopsFile = fluxSecrets;
    mode = "0400";
    restartUnits = ["flux-sops-age.service"];
  };
  services.flux.sops.ageKeyFile = lib.mkIf (builtins.pathExists fluxSecrets) config.sops.secrets.flux-age-key.path;
}
