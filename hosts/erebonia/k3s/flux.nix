{
  pkgs,
  inputs,
  ...
}:
import ./delivery.nix {
  inherit pkgs;
  publications = import ./registry-images.nix {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  };
}
