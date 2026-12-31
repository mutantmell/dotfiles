{pkgs}: let
  inherit (pkgs) lib;
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) registry renderOperator op manifests bootstrapPath images preload preloads;
  inherit (registry) charts operator flux;
  previous = import ../../hosts/erebonia/k3s/flux-bootstrap.nix {
    inherit pkgs;
    release = (builtins.fromJSON (builtins.readFile ../../lib/common/data/flux-releases.json)).previous;
  };
  chartOnly = renderOperator (charts.flux-operator // flux.comparisonChart);
  operatorBlob = digest:
    assert builtins.match "sha256:[0-9a-f]{64}" digest != null; "${preloads.flux-operator}/blobs/sha256/${lib.removePrefix "sha256:" digest}";
in {
  bootstrapTest = import ../modules/flux-bootstrap.nix {inherit pkgs images;};
  check = assert import ./test-pins.nix {inherit pkgs registry preload images;};
    pkgs.runCommand "cluster-dependencies" {
      nativeBuildInputs = [pkgs.kubernetes-helm (pkgs.python3.withPackages (p: [p.pyyaml p.jsonschema]))];
    } ''
      export HOME=$TMPDIR
      sha256sum -c <<EOF
      ${lib.removePrefix "sha256:" operator.image.digest}  ${operatorBlob operator.image.digest}
      ${lib.removePrefix "sha256:" operator.layer}  ${operatorBlob operator.layer}
      EOF
      tar -xOf ${operatorBlob operator.layer} data/flux-images/v${flux.version}/upstream-alpine.yaml >embedded.yaml
      python ${./validate-cluster.py} ${pkgs.writeText "registry.json" (builtins.toJSON registry)} ${operatorBlob operator.image.digest} ${manifests}/${bootstrapPath} ${op.package} \
        ${chartOnly.source} ${pkgs.writeText "previous.json" (builtins.toJSON previous.registry)} ${previous.op.source} ${previous.op.package} \
        ${../../hosts/erebonia/tests/flux-inventory.yaml}
      touch $out
    '';
}
