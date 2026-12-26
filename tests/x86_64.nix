{
  pkgs,
  nixosConfigurations,
}: {
  flux-generation = import ./modules/flux-generation.nix {inherit pkgs;};
  woodpecker-integration = import ./modules/woodpecker-integration.nix {
    inherit pkgs;
    inherit (nixosConfigurations.erebonia.config.services) k3s;
  };
}
