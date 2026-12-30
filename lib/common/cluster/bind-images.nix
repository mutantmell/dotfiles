# Run in a writable copy of the workload tree. Bind only reviewed quoted
# slots, including their expected counts. Select only the refs used here.
{
  lib,
  bindings,
  refs,
}: let
  bindFile = file: slots:
    assert lib.assertMsg (builtins.match "[a-z0-9_-]+/[a-z0-9_-]+[.]yaml" file != null)
    "Invalid workload image binding path: ${file}";
    let
      bindSlot = key: count:
        assert lib.assertMsg (builtins.match "[a-zA-Z][a-zA-Z0-9_]*" key != null && refs ? ${key} && builtins.isInt count && count > 0)
        "Invalid image binding ${key} in ${file}"; ''
          slot='"${"$"}{${key}}"'
          if [[ $(grep -Fo -- "$slot" "${file}" | wc -l) != ${toString count} ]]; then
            echo "Expected ${toString count} occurrences of $slot in ${file}" >&2
            exit 1
          fi
          substituteInPlace "${file}" --replace-fail "$slot" "\"$(cat ${refs.${key}})\""
        '';
    in ''
      test "$(realpath -e "${file}")" = "$PWD/${file}"
      chmod u+w "${file}"
      ${lib.concatStrings (lib.mapAttrsToList bindSlot slots)}
    '';
in
  lib.concatStrings (lib.mapAttrsToList bindFile bindings)
