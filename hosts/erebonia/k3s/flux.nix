{
  pkgs,
  inputs,
  self,
  ...
}:
import ./delivery.nix {
  inherit pkgs self;
  images = import ./woodpecker-images.nix {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  };
}
