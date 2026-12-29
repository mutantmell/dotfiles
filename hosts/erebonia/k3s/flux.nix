{
  pkgs,
  inputs,
  ...
}:
import ./delivery.nix {
  inherit pkgs;
  images = import ./woodpecker-images.nix {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  };
}
