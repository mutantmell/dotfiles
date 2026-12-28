# Supply an explicit manifest so cached compressed layers cannot change its digest.
{
  pkgs,
  images,
}: let
  inherit (pkgs.mmell.lib.data.cluster) woodpecker refs;
  local = import ./default.nix {inherit pkgs images;};
  preload = name: let
    external = woodpecker ? ${name};
    pin = woodpecker.${name};
    tag =
      if external
      then "${pin.imageName}:${pin.finalImageTag}"
      else local.tags.${name};
  in ''
    ref=$(cat ${local.refs.${name}})
    ${pkgs.lib.optionalString external ''
      if [ "$ref" != "${refs.${name}}" ]; then
        echo "Unexpected archive reference: $ref (expected ${refs.${name}})" >&2
        exit 1
      fi
    ''}
    # Invoking the worker's stream constructs a multi-GB containerDisk.
    # Check both containerd names and CRI visibility before starting it.
    if k3s ctr -n k8s.io images ls | ${pkgs.gawk}/bin/awk -v tag="${tag}" -v ref="$ref" -v digest="''${ref##*@}" '
      $1 == tag && $3 == digest { tagged = 1 }
      $1 == ref && $3 == digest { pinned = 1 }
      END { exit !(tagged && pinned) }
    ' && k3s crictl inspecti "$ref" >/dev/null 2>&1; then
      echo "Already present: $ref"
    else
      echo "Importing: $ref"
      ${local.stream name} | k3s ctr -n k8s.io images import -
      actual=$(k3s ctr -n k8s.io images ls | ${pkgs.gawk}/bin/awk '$1 == "${tag}" {print $3}')
      if [ "$actual" != "''${ref##*@}" ]; then
        echo "Unexpected imported digest for ${tag}: $actual (expected $ref)" >&2
        exit 1
      fi
      k3s ctr -n k8s.io images tag --force ${tag} "$ref"
      k3s crictl inspecti "$ref" >/dev/null
    fi
  '';
in
  pkgs.lib.concatMapStrings preload (builtins.attrNames woodpecker ++ ["pluginGitInternalCa" "workspaceInit" "dotfilesCiNix" "ciWorker"])
