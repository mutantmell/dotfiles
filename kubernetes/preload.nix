# dockerTools.pullImage writes a Docker archive. containerd recreates the
# manifest on import, so its digest differs from the upstream OCI index.
{
  pkgs,
  images,
}: let
  inherit (pkgs.mmell.lib.data.cluster) woodpecker importedDigests refs;
in
  pkgs.lib.concatMapStrings (name: let
    pin = woodpecker.${name};
    tag = "${pin.imageName}:${pin.finalImageTag}";
    digest = importedDigests.${name};
  in ''
    k3s ctr -n k8s.io images import ${images.${name}}
    actual=$(k3s ctr -n k8s.io images ls | ${pkgs.gawk}/bin/awk '$1 == "${tag}" {print $3}')
    if [ "$actual" != "${digest}" ]; then
      echo "Unexpected imported digest for ${tag}: $actual" >&2
      exit 1
    fi
    k3s ctr -n k8s.io images tag --force ${tag} ${refs.${name}}
    k3s crictl inspecti ${refs.${name}} >/dev/null
  '') (builtins.attrNames woodpecker)
