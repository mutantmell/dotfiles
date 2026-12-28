{pkgs, ...}: {
  cert-manager-fresh = import ./modules/cert-manager-fresh {inherit pkgs;};
  flux-generation = import ./modules/flux-generation.nix {inherit pkgs;};
  woodpecker-integration = import ./modules/woodpecker-integration.nix {
    inherit pkgs;
  };
}
