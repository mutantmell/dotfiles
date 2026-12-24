# The upstream index digest differs from the manifest reconstructed by
# containerd. Validate that manifest before exposing a digest reference.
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
    ${
      if name == "ciWorker"
      then "${images.${name}} | k3s ctr -n k8s.io images import -"
      else "k3s ctr -n k8s.io images import ${images.${name}}"
    }
    ref="${ref}"
    actual=$(k3s ctr -n k8s.io images ls | ${pkgs.gawk}/bin/awk '$1 == "${tag}" {print $3}')
    if [ "$actual" != "''${ref##*@}" ]; then
      echo "Unexpected imported digest for ${tag}: $actual" >&2
      exit 1
    fi
    k3s ctr -n k8s.io images tag --force ${tag} "$ref"
    k3s crictl inspecti "$ref" >/dev/null
  '';
in
  pkgs.lib.concatMapStrings preload (builtins.attrNames woodpecker ++ ["pluginGitInternalCa" "dotfilesCiNix" "ciWorker"])
