{
  pkgs,
  images,
}: let
  inherit (import ./flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
  inherit (import ./woodpecker-oci.nix {inherit pkgs images;}) repositories refs;
  tree = import ./cluster-tree.nix {inherit pkgs refs;};
  bundle = import ../../../lib/common/cluster/static-oci/bundle.nix {inherit pkgs tree;};
in {
  imports = [bootstrapModule (import ./registry.nix {inherit pkgs bundle repositories;})];

  services.k3s.images = archives;
  # Retire only the symlink managed by the old publisher. A retained Git
  # generation recreates it after verifying its own preloads on rollback.
  systemd.services.k3s.preStart = ''
    old=/var/lib/rancher/k3s/server/manifests/flux-ci-inputs.yaml
    if test -L "$old"; then rm "$old"; fi
  '';
}
