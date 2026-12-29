{pkgs, ...}: {
  flux-static-oci = import ./modules/flux-static-oci.nix {inherit pkgs;};
  flux-generation = import ./modules/flux-generation.nix {inherit pkgs;};
  flux-sops = import ./modules/flux-sops.nix {inherit pkgs;};
}
