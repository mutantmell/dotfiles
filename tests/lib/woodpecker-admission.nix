{
  pkgs,
  policies,
  imageEnv,
}:
pkgs.runCommand "woodpecker-admission" {
  nativeBuildInputs = [(pkgs.python3.withPackages (p: [p.pyyaml]))];
} ''
  python ${./test-admission.py} ${policies} ${../../.woodpecker/k8s-workspace-smoke.yml} ${imageEnv}
  touch "$out"
''
