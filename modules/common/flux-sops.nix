# Import on the single bootstrap server for an enrolled cluster. Match the
# public anchor format emitted by scripts/setup-flux-secrets.sh.
{
  config,
  lib,
  pkgs,
  ...
}: let
  anchor = "&flux_${config.networking.hostName}";
  lines = lib.splitString "\n" (builtins.readFile ../../.sops.yaml);
  matches = lib.filter (lib.hasInfix "${anchor} ") lines;
  recipient = lib.removePrefix "  - ${anchor} " (builtins.head matches);
in {
  services.flux.sops = lib.mkIf (matches != [] && matches != ["  - ${anchor} REPLACE_WITH_PUBLIC_AGE_RECIPIENT"]) {
    ageKeyFile = "/persist/var/lib/sops-flux/age.key";
    ageRecipientFile = assert lib.assertMsg (builtins.length matches == 1 && builtins.match "age1pq1[a-z0-9]+" recipient != null)
    "Expected one public PQ recipient for ${anchor} in .sops.yaml";
      toString (pkgs.writeText "flux-recipient" "${recipient}\n");
  };
}
