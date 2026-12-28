# The QCOW2 digest is only known after the host build. Bind the verified
# references and source to the same commit, even if Git and imports finish
# in the opposite order. An unavailable source must never consume a new map.
{
  pkgs,
  images,
  git,
}: let
  inherit (pkgs) lib;
  inherit (import ./default.nix {inherit pkgs images;}) refs;
  inputs = pkgs.runCommand "ci-inputs.json" {nativeBuildInputs = [pkgs.jq];} ''
    jq -e \
      ${lib.concatMapStringsSep " " (key: "--rawfile ${key} ${refs.${key}}") (builtins.attrNames refs)} '
      .items[] | select(.kind=="GitRepository") |
      ("ci-" + .spec.ref.commit) as $name |
      {apiVersion:"v1",kind:"List",items:[
        {apiVersion:"v1",kind:"ConfigMap",immutable:true,
         metadata:{name:$name,namespace:"flux-system"},
         data:($ARGS.named | map_values(rtrimstr("\n")))},
        (.metadata.name=$name),
        {apiVersion:"v1",kind:"ConfigMap",
         metadata:{name:"ci-selection",namespace:"flux-system",
                   labels:{"reconcile.fluxcd.io/watch":"Enabled"}},
         data:{ciSource:$name}}
      ]}' ${git.source} > "$out"
  '';
in {
  # Publish the immutable inputs and watchable selector through one stable k3s AddOn only after all imports
  # and CRI inspections succeed. Preserve the last known inputs on failure.
  publish = ''
    ${import ./preload.nix {inherit pkgs images;}}
    dir=/var/lib/rancher/k3s/server/manifests
    ln -sfn ${inputs} "$dir/.ci-inputs.tmp"
    mv -Tf "$dir/.ci-inputs.tmp" "$dir/flux-ci-inputs.yaml"
  '';
}
