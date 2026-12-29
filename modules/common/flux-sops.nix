# Import on the single bootstrap server for an enrolled cluster. Match the
# public anchor format emitted by scripts/setup-flux-secrets.sh.
{
  config,
  lib,
  pkgs,
  ...
}: let
  prefix = "  - &flux_${config.networking.hostName} ";
  lines = lib.splitString "\n" (builtins.readFile ../../.sops.yaml);
  entry = lib.findFirst (lib.hasPrefix prefix) null lines;
in {
  services.flux.sops = lib.mkIf (entry != null) {
    ageKeyFile = "/persist/var/lib/sops-flux/age.key";
    ageRecipientFile = toString (pkgs.writeText "flux-recipient" "${lib.removePrefix prefix entry}\n");
  };
}
