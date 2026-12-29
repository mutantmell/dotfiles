{pkgs}: let
  inherit (pkgs) lib;
  hosts =
    lib.filter (name: builtins.pathExists (../../hosts + "/${name}/kubernetes"))
    (builtins.attrNames (builtins.readDir ../../hosts));
  checkHost = host: let
    tree = import ../../lib/common/cluster/flux-tree.nix {inherit lib host;};
    # Use the host selection with a disposable clean commit, even in a dirty checkout.
    fixture = import ./oci-fixture.nix {
      inherit pkgs;
      self.rev = builtins.hashString "sha1" "ownership-test";
    };
    k3s =
      (import (pkgs.path + "/nixos") {
        system = "x86_64-linux";
        configuration = {
          imports = [
            (
              if host == "erebonia"
              then fixture.module
              else
                import (../../hosts + "/${host}/k3s/flux.nix") {
                  inherit pkgs;
                  self.rev = builtins.hashString "sha1" "ownership-test";
                }
            )
          ];
          system.stateVersion = "26.05";
          services.k3s.enable = true;
          services.k3s.package = pkgs.mmell.k3s;
        };
      }).config.services.k3s;
  in ''
    python ${./kubernetes_ownership.py} ${tree} ${lib.escapeShellArg host} \
      ${k3s.manifests.flux-infrastructure.source} ${k3s.manifests.flux-root.source} \
      ${k3s.autoDeployCharts.flux-operator.source}
  '';
in
  pkgs.runCommand "kubernetes-ownership" {
    nativeBuildInputs = [pkgs.kustomize pkgs.age pkgs.sops (pkgs.python3.withPackages (p: [p.pyyaml]))];
  } ''
    cp ${../../.sops.yaml} .sops.yaml
    cp ${./kubernetes_ownership.py} kubernetes_ownership.py
    PYTHONPATH=$PWD python ${./test_kubernetes_ownership.py}
    # The shared tree must work without any host files in its checkout.
    python ${./kubernetes_ownership.py} ${../../kubernetes}
    ${lib.concatMapStringsSep "\n" checkHost hosts}
    touch "$out"
  ''
