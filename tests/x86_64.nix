{pkgs, ...}: let
  generation = import ./modules/flux-static-oci.nix {inherit pkgs;};
in {
  flux-static-oci = generation;
  flux-generation = generation;
  flux-sops = import ./modules/flux-sops.nix {inherit pkgs;};
}
