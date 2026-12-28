# Verify the pinned chart and render it in the static inventory check.
{pkgs}:
pkgs.fetchurl {
  name = "rke2-charts.rancher.io-rke2-multus-4.2.411.tgz";
  url = "https://rke2-charts.rancher.io/assets/rke2-multus/rke2-multus-v4.2.411.tgz";
  hash = "sha256-+Z98LpMLl4IHAuzkv1VBhWPC+raxtC9UlOiJTYHZEgI=";
}
