{pkgs, ...}: {
  projectRootFile = "flake.nix";
  settings.global.excludes = [
    "**/secrets/**"
    "hosts/*/kubernetes/**/*.sops.yaml"
    "**/hardware-configuration.nix"
    "llm-notes/**"
    # Vendored upstream release, checksum-verified in flux-bootstrap-guards.
    "kubernetes/bases/kubevirt-operator/kubevirt-operator.yaml"
  ];
  programs.alejandra.enable = true;
  programs.prettier.enable = true;
  programs.ruff.enable = true;
  programs.shellcheck.enable = true;
  programs.shfmt = {
    enable = true;
    indent_size = 2;
  };
  programs.statix.enable = true;
}
