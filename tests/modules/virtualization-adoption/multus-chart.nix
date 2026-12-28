# Test-only input for rendering and the isolated Helm repository.
{pkgs}:
pkgs.fetchurl {
  name = "rke2-charts.rancher.io-rke2-multus-4.2.411.tgz";
  url = "https://rke2-charts.rancher.io/assets/rke2-multus/rke2-multus-v4.2.411.tgz";
  hash = "sha256-+Z98LpMLl4IHAuzkv1VBhWPC+raxtC9UlOiJTYHZEgI=";
}
