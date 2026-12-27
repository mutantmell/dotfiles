# Preserve the existing flux-root AddOn inventory across the change to native
# pilot manifests. Only the public CA and pinned Git source come from NixOS.
{
  pkgs,
  source,
}:
pkgs.runCommand "flux-root.json" {nativeBuildInputs = [pkgs.yq-go];} ''
  yq eval-all -p=yaml -o=json \
    'select(fileIndex == 0).items += [select(fileIndex == 1)] | select(fileIndex == 0)' \
    ${source} ${../../../kubernetes/bootstrap/erebonia/pilot-root.yaml} > "$out"
''
