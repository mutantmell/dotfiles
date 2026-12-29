{pkgs, ...}: {
  flux-generation = import ./modules/flux-generation.nix {inherit pkgs;};
  flux-sops = import ./modules/flux-sops.nix {inherit pkgs;};
}
