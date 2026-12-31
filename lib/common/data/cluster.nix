{
  lib,
  releases ? builtins.fromJSON (builtins.readFile ./flux-releases.json),
  release ? releases.current,
}: let
  fluxNamespace = {
    registry = "ghcr.io";
    repository = "fluxcd";
  };
  charts = {
    flux-operator = {
      name = "flux-operator";
      repo = "oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator";
      inherit (release.chart) version hash;
    };
  };
  woodpecker = lib.mapAttrs (_: import ../cluster/local-images/archive-pin.nix) {
    pluginGit = {
      imageName = "docker.io/woodpeckerci/plugin-git";
      imageDigest = "sha256:b8d2401997be68ec25d62bd753fe5d30236e029fe007a5e823177e0e485ae205";
      hash = "sha256-rhYk9ADg/AkVCwm82TuCDagaZ5dtyxn5T3CJ9KG17go=";
      finalImageName = "docker.io/woodpeckerci/plugin-git";
      finalImageTag = "2.12.1";
    };
    agent = {
      imageName = "docker.io/woodpeckerci/woodpecker-agent";
      imageDigest = "sha256:9cf65859a977c20b44f27d4a1d69a5d1fcb2dfae21d2f6a08711f2b3cfac4e72";
      hash = "sha256-kwxiJLcJlV1558D6/YX4eKFfOqFhA7MFlYLceEempdY=";
      finalImageName = "docker.io/woodpeckerci/woodpecker-agent";
      finalImageTag = "v3.21.0";
    };
  };
  localTags = {
    workspaceInit = "1";
    pluginGitInternalCa = "${woodpecker.pluginGit.finalImageTag}-internal-ca";
    ci = "0.1.3";
  };
in {
  inherit charts woodpecker localTags;
  operator = {
    version = charts.flux-operator.version;
    # Linux amd64 manifest and embedded distribution layer.
    image = {
      registry = "ghcr.io";
      repository = "controlplaneio-fluxcd/flux-operator";
      inherit (release.operator) digest;
    };
    inherit (release.operator) layer;
  };
  flux = {
    version = release.distribution;
    namespace = fluxNamespace;
    # Real chart-only comparison with the current Operator image.
    comparisonChart = releases.previous.chart;
  };
}
