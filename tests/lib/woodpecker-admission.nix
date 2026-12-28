{
  pkgs,
  policies,
}: let
  # Match the appVersion of Erebonia's Kyverno chart 3.8.1.
  cli = pkgs.fetchurl {
    url = "https://github.com/kyverno/kyverno/releases/download/v1.18.1/kyverno-cli_v1.18.1_linux_x86_64.tar.gz";
    hash = "sha256-Xmu6nKhb7sbJPpTKf7CXKmbfOy5nY2oIvvCQzT/GU1w=";
  };
in
  pkgs.runCommand "woodpecker-admission" {
    nativeBuildInputs = [(pkgs.python3.withPackages (p: [p.pyyaml]))];
  } ''
    export HOME=$TMPDIR
    tar -xzf ${cli} kyverno
    python ${./test-admission.py} ${policies}
    sed -n 's/^[[:space:]]*image: //p' ${../../.woodpecker/k8s-workspace-smoke.yml} | while read -r image; do
      grep -F "$image" ${policies} >/dev/null
    done
    touch "$out"
  ''
