# Package an already resolved, reviewed source tree. Keep Flux's content
# media type and pin the timestamp so the manifest identity is stable.
{
  pkgs,
  tree,
}:
pkgs.runCommand "flux-oci-layout" {nativeBuildInputs = [pkgs.fluxcd pkgs.oras];} ''
  export HOME="$TMPDIR"
  flux build artifact --path ${tree} --output layer.tgz
  printf '{}' >config
  oras push --oci-layout "$out:release" \
    --annotation org.opencontainers.image.created=1970-01-01T00:00:00Z \
    --config config:application/vnd.cncf.flux.config.v1+json \
    layer.tgz:application/vnd.cncf.flux.content.v1.tar+gzip
''
