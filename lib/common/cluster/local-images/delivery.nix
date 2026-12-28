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
  bootstrap = ../../../../kubernetes/bootstrap/erebonia;
  root = file:
    pkgs.runCommand file {nativeBuildInputs = [pkgs.jq];} ''
      name=$(jq -er '.items[] | select(.kind=="ConfigMap") | .metadata.name' ${inputs})
      substitute ${bootstrap + "/${file}.yaml"} "$out" --replace-fail ci-REVISION "$name"
    '';
  inputs = pkgs.runCommand "ci-inputs.json" {nativeBuildInputs = [pkgs.jq];} ''
    jq -e \
      ${lib.concatMapStringsSep " " (key: "--rawfile ${key} ${refs.${key}}") (builtins.attrNames refs)} '
      .items[] | select(.kind=="GitRepository") |
      ("ci-" + .spec.ref.commit) as $name |
      {apiVersion:"v1",kind:"List",items:[
        {apiVersion:"v1",kind:"ConfigMap",immutable:true,
         metadata:{name:$name,namespace:"flux-system"},
         data:($ARGS.named | map_values(rtrimstr("\n")))},
        (.metadata.name=$name)
      ]}' ${git.source} > "$out"
  '';
in {
  manifests = {
    flux-ci.source = bootstrap + "/ci.yaml";
    flux-kyverno-root.source = bootstrap + "/kyverno-root.yaml";
    flux-build-policies-root.source = root "build-policies-root";
    flux-woodpecker-agent-root.source = root "woodpecker-agent-root";
    flux-woodpecker-worker-root.source = root "woodpecker-worker-root";
  };

  # Publish both objects through one stable k3s AddOn only after all imports
  # and CRI inspections succeed. Preserve the last known inputs on failure.
  publish = ''
    ${import ./preload.nix {inherit pkgs images;}}
    dir=/var/lib/rancher/k3s/server/manifests
    ln -sfn ${inputs} "$dir/.ci-inputs.tmp"
    mv -Tf "$dir/.ci-inputs.tmp" "$dir/flux-ci-inputs.yaml"
  '';
}
