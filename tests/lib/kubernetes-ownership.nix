{pkgs}: let
  inherit (pkgs) lib;
  hosts =
    lib.filter (name: builtins.pathExists (../../hosts + "/${name}/kubernetes"))
    (builtins.attrNames (builtins.readDir ../../hosts));
  checkHost = host: let
    # Audit the checkout before flux-tree removes build-only Nix files.
    root = ../../hosts + "/${host}/kubernetes";
    nixFiles = lib.filter (path: lib.hasSuffix ".nix" (toString path)) (lib.filesystem.listFilesRecursive root);
    approved = lib.optionals (host == "erebonia") [
      (root + "/default.nix")
      (root + "/workloads/woodpecker/archives.nix")
      (root + "/workloads/woodpecker/images.nix")
    ];
    tree = import ../../lib/common/cluster/flux-tree.nix {inherit lib host;};
    fixture = import ./oci-fixture.nix {inherit pkgs;};
    k3s =
      (import (pkgs.path + "/nixos") {
        system = "x86_64-linux";
        configuration = {
          imports = [
            (
              if host == "erebonia"
              then fixture.module
              else import (../../hosts + "/${host}/k3s/flux.nix") {inherit pkgs;}
            )
          ];
          system.stateVersion = "26.05";
          services.k3s.enable = true;
          services.k3s.package = pkgs.mmell.k3s;
        };
      }).config.services.k3s;
  in
    assert lib.assertMsg (lib.subtractLists approved nixFiles == [] && lib.all (path: builtins.readFileType path == "regular") approved)
    "Unexpected or missing build files under hosts/${host}/kubernetes"; ''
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
