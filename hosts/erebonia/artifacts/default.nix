# Both the cluster and Saint-Arkh use the registry address seen by containerd.
args:
import ../../../lib/common/artifacts/woodpecker (args
  // {
    registry = (import ./registry-endpoints.nix).images;
  })
