# Verify the pinned chart and render it in the static inventory check.
{pkgs}: let
  chart = builtins.readFile ../../../hosts/erebonia/kubernetes/workloads/multus-chart/chart.yaml;
  versions =
    builtins.concatMap (line: let
      match = builtins.match "  version: ([^ ]+)" line;
    in
      pkgs.lib.optional (match != null) (builtins.head match))
    (pkgs.lib.splitString "\n" chart);
  version = assert builtins.length versions == 1; builtins.head versions;
in
  pkgs.fetchurl {
    name = "rke2-charts.rancher.io-rke2-multus-${version}.tgz";
    url = "https://rke2-charts.rancher.io/assets/rke2-multus/rke2-multus-${version}.tgz";
    hash = "sha256-i+Y1RH43jJQTy2r7+pOSTVRZBUAiJ3vRgpuIf7R2W/0=";
  }
