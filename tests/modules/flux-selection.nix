# Produce an image and matching manifest for one disposable Git commit.
{
  pkgs,
  version,
}: let
  inherit (import ./flux-proof.nix {inherit pkgs version;}) name image writeTemplate;
in
  pkgs.runCommand "flux-fixture-${version}" {
    nativeBuildInputs = [pkgs.python3];
  } ''
    set -euo pipefail
    mkdir "$out"
    cd "$out"
    python ${../../lib/common/cluster/local-images/archive-ref.py} ${name}:${version} meta <${image}
    python ${../../lib/common/cluster/local-images/stream-oci.py} meta <${image} | tar xf -
    cp meta/ref .
    echo ${version} >version
    mkdir manifests
    cp meta/manifest "manifests/$(cut -d@ -f2 ref)"
    for blob in blobs/sha256/*; do mv "$blob" "blobs/sha256:''${blob##*/}"; done
    ${pkgs.lib.removeSuffix "\n" writeTemplate}
    IMAGE=$(cat ref) bash ${./flux-render.sh} template >deployment.yaml
  ''
