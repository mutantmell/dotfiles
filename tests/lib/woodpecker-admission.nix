{
  pkgs,
  policies,
  imageEnv,
}: let
  version = (import ./workload-pins.nix {inherit (pkgs) lib;}).kyverno.controller.finalImageTag;
  cli = pkgs.fetchurl {
    url = "https://github.com/kyverno/kyverno/releases/download/${version}/kyverno-cli_${version}_linux_x86_64.tar.gz";
    hash = "sha256-NX6vHfi8JN3Vpzl5+t6q5qAy6HEPEa8mQil1bklWv0o=";
  };
in
  pkgs.runCommand "woodpecker-admission" {
    nativeBuildInputs = [(pkgs.python3.withPackages (p: [p.pyyaml]))];
  } ''
    export HOME=$TMPDIR
    tar -xzf ${cli} kyverno
    python ${./test-admission.py} ${policies} ${../../.woodpecker/k8s-workspace-smoke.yml} ${imageEnv}
    touch "$out"
  ''
