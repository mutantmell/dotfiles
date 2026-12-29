# Package an already resolved, reviewed source tree. Keep Flux's content
# media type and pin the timestamp so the manifest identity is stable.
{
  pkgs,
  tree,
  revision,
}:
assert builtins.match "[0-9a-f]{40}" revision != null;
  pkgs.runCommand "flux-oci-layout" {nativeBuildInputs = [pkgs.fluxcd pkgs.oras];} ''
    export HOME="$TMPDIR"
    flux build artifact --path ${tree} --output layer.tgz
    printf '{}' >config
    oras push --oci-layout "$out:release" \
      --annotation org.opencontainers.image.created=1970-01-01T00:00:00Z \
      --annotation org.opencontainers.image.revision=${revision} \
      --config config:application/vnd.cncf.flux.config.v1+json \
      layer.tgz:application/vnd.cncf.flux.content.v1.tar+gzip
  ''
