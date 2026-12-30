{
  pkgs,
  inputs,
  ...
}:
import ./delivery.nix {
  inherit pkgs;
  catalog = import ../artifacts {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  };
}
