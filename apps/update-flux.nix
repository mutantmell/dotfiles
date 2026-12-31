{pkgs}: let
  python = pkgs.python3.withPackages (p: [p.pyyaml]);
  script = pkgs.writeShellApplication {
    name = "update-flux";
    runtimeInputs = [pkgs.kubernetes-helm pkgs.skopeo pkgs.nix];
    text = ''
      export FLUX_DEFAULT_POLICY=${pkgs.skopeo}/etc/containers/default-policy.json
      exec ${python}/bin/python3 ${./update_flux.py} "$@"
    '';
  };
in {
  type = "app";
  program = "${script}/bin/update-flux";
}
