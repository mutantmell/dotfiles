{lib}: let
  fluxNamespace = {
    registry = "ghcr.io";
    repository = "fluxcd";
  };
  charts = {
    flux-operator = {
      name = "flux-operator";
      repo = "oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator";
      version = "0.65.0";
      hash = "sha256-Dmlvg8mySgua+NYjBjtDE6JE7dFxe9wzGDkv/LqKydA=";
    };
    kyverno = {
      repo = "https://kyverno.github.io/kyverno";
      name = "kyverno";
      version = "3.8.1";
      hash = "sha256-oz81uDtpkdr2obHPmVvsvjaXR/zYRBHVCJ1VpA7krg0=";
    };
    cert-manager = {
      repo = "https://charts.jetstack.io";
      name = "cert-manager";
      version = "v1.20.2";
      hash = "sha256-0qUL1EoJ2DjCV2qPPfyhUkWXxzk8+Ngqs+yKRlue63k=";
    };
  };
  woodpecker = lib.mapAttrs (_: import ../cluster/local-images/archive-pin.nix) {
    pluginGit = {
      imageName = "docker.io/woodpeckerci/plugin-git";
      imageDigest = "sha256:8995e4745cf57dcee659db94d43598fd181b1b370671db2c9ccf7b0b2a8f31c8";
      hash = "sha256-62wLzNXA+U4I6r1b8tf2zIL3mi4Gf1hXeLmWhdPbTjE=";
      finalImageName = "docker.io/woodpeckerci/plugin-git";
      finalImageTag = "2.9.1";
    };
    agent = {
      imageName = "docker.io/woodpeckerci/woodpecker-agent";
      imageDigest = "sha256:aecf04600c2f19c7ea79202177fadda8b8331d105ed981f0a8fd4725cf1df9e7";
      hash = "sha256-iClWLAbN0tsCyQ0B67IXVKqDAUxAmZmA4W5USd9Bsu8=";
      finalImageName = "docker.io/woodpeckerci/woodpecker-agent";
      finalImageTag = "v3.15.0";
    };
  };
  importedDigests = {
    agent = "sha256:ca82786e6ab92cec9afd4b6ea5c740a42a88212dedb1e62dd0cad798e7403ace";
    pluginGit = "sha256:368b1c32f4d3f574cc1021025fc9c44b8fb6924fe4e71af967715f3eb47c1b39";
  };
  localTags = {
    workspaceInit = "1";
    pluginGitInternalCa = "2.9.1-internal-ca";
    ci = "0.1.3";
  };
in {
  inherit charts woodpecker importedDigests localTags;
  refs =
    lib.mapAttrs (name: image: "${image.imageName}@${importedDigests.${name}}") woodpecker;
  operator = {
    version = "0.65.0";
    # Linux amd64 manifest and embedded distribution layer.
    image = {
      registry = "ghcr.io";
      repository = "controlplaneio-fluxcd/flux-operator";
      digest = "sha256:38cedbde15af266115f81068b4a089920bafe89cfa94e2c40ce0e06b636ab44d";
    };
    layer = "sha256:5f285f73a75fb2cbb89c77773f03d5e19c3b01f66960355de48df34e0970bcfa";
  };
  flux = {
    version = "2.10.2";
    namespace = fluxNamespace;
    # Real chart-only comparison with the current Operator image.
    comparisonChart = {
      version = "0.64.0";
      hash = "sha256-x0mb72xe/Ouq7u8T3j0jympbTNfIp/RKgg7hboBOKUQ=";
    };
  };
}
