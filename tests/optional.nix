{
  pkgs,
  nixosConfigurations,
}: {
  woodpecker-integration = import ./modules/woodpecker-integration.nix {
    inherit pkgs;
    inherit (nixosConfigurations.erebonia.config.services) k3s;
  };
}
