{pkgs}: let
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) preloads;
  app = import ../../apps/update-flux.nix {inherit pkgs;};
in
  pkgs.runCommand "update-flux" {
    nativeBuildInputs = [(pkgs.python3.withPackages (p: [p.pyyaml]))];
  } ''
    ${app.program} --help
    cp ${../../apps/update_flux.py} update_flux.py
    mkdir -p lib/common/data
    cp ${../../lib/common/data/flux-releases.json} lib/common/data/flux-releases.json
    PYTHONPATH=. python ${./update-flux.py} ${preloads.flux-operator}
    touch "$out"
  ''
