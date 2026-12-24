{lib}: let
  fluxNamespace = {
    registry = "ghcr.io";
    repository = "fluxcd";
  };
  fluxImage = name: digest: {
    inherit (fluxNamespace) registry;
    repository = "${fluxNamespace.repository}/${name}";
    inherit digest;
  };
  charts = {
    flux-operator = {
      name = "flux-operator";
      repo = "oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator";
      version = "0.65.0";
      hash = "sha256-Dmlvg8mySgua+NYjBjtDE6JE7dFxe9wzGDkv/LqKydA=";
    };
    flux2 = {
      repo = "https://fluxcd-community.github.io/helm-charts";
      name = "flux2";
      version = "2.18.4";
      hash = "sha256-Ji8GRuYP/bUP+clE3QpkVcp+ZDWbI3/4ou3WC1kW9Xo=";
    };
    multus = {
      repo = "https://rke2-charts.rancher.io";
      name = "rke2-multus";
      version = "4.2.411";
      hash = "sha256-+Z98LpMLl4IHAuzkv1VBhWPC+raxtC9UlOiJTYHZEgI=";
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
  identity = chart: {inherit (chart) version hash;};
  woodpecker = lib.mapAttrs (_: import ../../../kubernetes/archive-pin.nix) {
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
    busybox = {
      imageName = "docker.io/library/busybox";
      imageDigest = "sha256:cbf412bcf1379481c80f65208703910fe543b3a948ae74a32a10ca3789dc13ab";
      hash = "sha256-lNRjxvfaVXfZzF6ddywsu1ybV+QRwjTo/BKvSb3DDbY=";
      finalImageName = "busybox";
      finalImageTag = "stable-musl";
    };
  };
  importedDigests = {
    agent = "sha256:ca82786e6ab92cec9afd4b6ea5c740a42a88212dedb1e62dd0cad798e7403ace";
    pluginGit = "sha256:368b1c32f4d3f574cc1021025fc9c44b8fb6924fe4e71af967715f3eb47c1b39";
    busybox = "sha256:e132c997145ac95b86626f3ffe0086ea93e9706615cd687d5c828834ca302cb8";
  };
  localTags = {
    pluginGitInternalCa = "2.9.1-internal-ca";
    ci = "0.1.3";
  };
in {
  inherit charts identity woodpecker importedDigests localTags;
  refs =
    lib.mapAttrs (name: image: "${image.imageName}@${importedDigests.${name}}") woodpecker;
  kubevirt = {
    version = "v1.8.3";
    hash = "sha256-EoGkxQDbiBjJLabpF0EYFup5WDPyjeYY9IHTzjv+96k=";
  };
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
    version = "2.8.8";
    namespace = fluxNamespace;
    # Offline tags required by the existing 2.18.4 chart, including its hook.
    rehearsal = {
      reflector = fluxImage "image-reflector-controller" "sha256:45b219b1baddedcc0d6cd09da77c57d235bd225652eafb168981fb78cede640d";
      reflectorHash = "sha256-Kic6Q0YbomfznKz4kJdKbILj8YZUK/+X3LKhyNsrMQs=";
      cliHash = "sha256-h9aTVOFxlRadZpwx64hfBsOeMY6OC1Fo7VVO4vjJWs8=";
      tags = {
        image-reflector-controller = "v1.1.2";
        helm-controller = "v1.5.5";
        kustomize-controller = "v1.8.5";
        notification-controller = "v1.8.4";
        source-controller = "v1.8.5";
      };
    };
    # Real chart-only comparison with the current Operator image.
    comparisonChart = {
      version = "0.64.0";
      hash = "sha256-x0mb72xe/Ouq7u8T3j0jympbTNfIp/RKgg7hboBOKUQ=";
    };
    # Skopeo OCI layouts for the offline VM only.
    preloadHashes = {
      flux-operator = "sha256-9nahXJwJaUA6UHja2ec1iG78GIAiVJlTlmmXdbsjO+U=";
      helm-controller = "sha256-MQaTuAXG/BpqmCQz/ZfLrvuxzOdnj7H8f67WlNXXgX4=";
      kustomize-controller = "sha256-+xxMB4MYk13QBfMuJNtqupRffqKbM7/66kwR5oGpfC4=";
      notification-controller = "sha256-LSM0+u405vkqMyqTcrD/+PiB+5+QZHCxMFz3DRFjylI=";
      source-controller = "sha256-Yyn8jSnBuo/ScpJJdG3ILieOX9Nx+C1uGL06XM9WjG0=";
    };
    cli = fluxImage "flux-cli" "sha256:3113a880461938a47ab2ec877aecbf19c570e4df9848d20228d1b4d2c7f8a764";
    controllers = lib.mapAttrs fluxImage {
      source-controller = "sha256:65172e2405cf95b92c4b00cefd28d5e8ffd1f81d6d097f85c6e83a9c557c9def";
      kustomize-controller = "sha256:70e2a25edeee82690e68662409fb1b60f7d3084c93435e8ab5337a6e0244ffed";
      helm-controller = "sha256:b4b8f7715cc7cb61382eeb82bea108d1bdd965b00e7192c5dc9ab7436a33658b";
      notification-controller = "sha256:75842ecfcca4397a788051d6b00ec34f96ea74788c92d9c360fc4d196ea04551";
    };
  };
}
