# Supply an explicit manifest so cached compressed layers cannot change its digest.
{
  pkgs,
  images,
}: let
  inherit (pkgs.mmell.lib.data.cluster) woodpecker refs;
  local = import ./local-images.nix {inherit pkgs images;};
  preload = name: let
    external = woodpecker ? ${name};
    pin = woodpecker.${name};
    tag =
      if external
      then "${pin.imageName}:${pin.finalImageTag}"
      else local.tags.${name};
    ref =
      if external
      then refs.${name}
      else "$(cat ${local.refs.${name}})";
  in ''
    ${local.stream name} | k3s ctr -n k8s.io images import -
    ref="${ref}"
    actual=$(k3s ctr -n k8s.io images ls | ${pkgs.gawk}/bin/awk '$1 == "${tag}" {print $3}')
    if [ "$actual" != "''${ref##*@}" ]; then
      echo "Unexpected imported digest for ${tag}: $actual (expected $ref)" >&2
      exit 1
    fi
    k3s ctr -n k8s.io images tag --force ${tag} "$ref"
    k3s crictl inspecti "$ref" >/dev/null
  '';
in
  pkgs.lib.concatMapStrings preload (builtins.attrNames woodpecker ++ ["pluginGitInternalCa" "workspaceInit" "dotfilesCiNix" "ciWorker"])
