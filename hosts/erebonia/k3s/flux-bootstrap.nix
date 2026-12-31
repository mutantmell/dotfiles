# Select the reviewed release for offline imports, rendering and lifecycle checks.
{
  pkgs,
  release ? (builtins.fromJSON (builtins.readFile ../../../lib/common/data/flux-releases.json)).current,
}:
import ../../../lib/common/cluster/flux-bootstrap.nix {
  inherit pkgs;
  inherit (release) controllerDigests preloadHashes;
  base = import ../../../lib/common/data/cluster.nix {
    inherit (pkgs) lib;
    inherit release;
  };
  host = "erebonia";
}
