# Temporary interlock for the one-way #387 transition. Keep the host
# independent of Kubernetes API availability. The operator verifies actual
# ownership and admission before approving each exact closure.
{
  config,
  lib,
  ...
}: let
  manifests = config.services.k3s.manifests;
  adopting = manifests.flux-platform-roots.enable or false;
in {
  config = lib.mkIf (manifests.flux-platform.enable or false) {
    environment.etc."flux-handoff".text =
      if adopting
      then "adopt"
      else "stage";
    system.preSwitchChecks.fluxHandoff = builtins.readFile ./flux-handoff.sh;
  };
}
