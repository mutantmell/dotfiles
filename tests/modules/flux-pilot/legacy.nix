# Recreate only the legacy AddOn for disposable migration rehearsals.
{
  pkgs,
  source,
}:
pkgs.runCommand "legacy-pilot.json" {nativeBuildInputs = [pkgs.yq-go];} ''
  yq eval-all -p=yaml -o=json \
    'select(fileIndex == 0).items += [select(fileIndex == 1)] | select(fileIndex == 0)' \
    ${source} ${./pilot-root.yaml} > "$out"
''
