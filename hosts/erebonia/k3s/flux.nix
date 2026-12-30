{
  pkgs,
  inputs,
  ...
}:
import ./delivery.nix {
  inherit pkgs;
  inherit (import ../workloads {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  }) bundle repositories;
}
