{pkgs, ...}: {
  flux-generation = import ./modules/flux-generation.nix {inherit pkgs;};
}
