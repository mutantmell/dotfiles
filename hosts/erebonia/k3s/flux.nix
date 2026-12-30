{
  pkgs,
  inputs,
  ...
}:
import ./delivery.nix {
  inherit pkgs;
  inherit (import ../kubernetes {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  }) bundle repositories;
}
