{
  pkgs,
  source,
}: let
  # Compare the path with Erebonia's active link without building the OCI
  # bundle (including the worker image) on the operator's workstation.
  expected = builtins.unsafeDiscardStringContext (toString source);
  tree = import ../lib/common/cluster/flux-tree.nix {
    inherit (pkgs) lib;
    host = "erebonia";
  };
  inventory = pkgs.runCommand "erebonia-flux-inventory" {nativeBuildInputs = [pkgs.kustomize pkgs.yq-go];} ''
    set -o pipefail
    mkdir "$out"
    cd ${tree}
    for dir in hosts/erebonia/kubernetes/infrastructure{,/ci}; do
      kustomize build "$dir" > "$TMPDIR/rendered"
      yq -N 'select(.kind == "Kustomization") | .metadata.name' "$TMPDIR/rendered" >> "$out/roots"
      yq -N 'select(.kind == "Kustomization" and .spec.targetNamespace == "flux-platform") | .spec.path' "$TMPDIR/rendered" |
        while read -r child; do
          kustomize build "$child" | yq -N 'select(.kind == "HelmRelease") | .metadata.name'
        done >> "$out/releases"
    done
    test -s "$out/roots"
    test -s "$out/releases"
  '';
  script = pkgs.writeShellApplication {
    name = "verify-flux";
    runtimeInputs = [pkgs.openssh];
    text = ''
      export PYTHONPATH=${pkgs.linkFarm "verify-flux-lib" {"verify_flux.py" = ./verify_flux.py;}}
      exec ${pkgs.python3}/bin/python -P ${./verify-flux.py} \
        ${expected} ${../lib/common/data/flux-releases.json} ${inventory} "$@"
    '';
  };
in {
  type = "app";
  program = "${script}/bin/verify-flux";
}
