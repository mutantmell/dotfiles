# Verify the pinned chart and render it in the static inventory check.
{pkgs}: let
  version = (import ../workload-pins.nix {inherit (pkgs) lib;}).multus;
in
  pkgs.fetchurl {
    name = "rke2-charts.rancher.io-rke2-multus-${version}.tgz";
    url = "https://rke2-charts.rancher.io/assets/rke2-multus/rke2-multus-${version}.tgz";
    hash = "sha256-i+Y1RH43jJQTy2r7+pOSTVRZBUAiJ3vRgpuIf7R2W/0=";
  }
