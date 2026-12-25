{
  pkgs,
  nixpkgs,
}: let
  pki = pkgs.mmell.lib.data.pki;
  inherit (pkgs.mmell.lib.data.cluster) woodpecker;
  uid = 1000;
  gid = 1000;
  internalCaBundle = pkgs.runCommand "internal-ca-bundle.crt" {} ''
    cat ${pki.root} ${pki.intermediate} > "$out"
  '';
  ciWorkerImage = import ../../../packages/ci-worker-image {
    inherit nixpkgs;
    system = pkgs.stdenv.hostPlatform.system;
    caCerts = with pki; [root intermediate];
  };
  pluginGitImage = pkgs.dockerTools.pullImage woodpecker.pluginGit;
in {
  agent = pkgs.dockerTools.pullImage woodpecker.agent;

  pluginGit = pluginGitImage;

  pluginGitInternalCa = pkgs.dockerTools.buildImage {
    fromImage = pluginGitImage;
    name = "localhost/woodpecker-plugin-git";
    tag = pkgs.mmell.lib.data.cluster.localTags.pluginGitInternalCa;
    copyToRoot = pkgs.runCommand "woodpecker-plugin-git-internal-ca-root" {} ''
      mkdir -p "$out/etc/ssl/certs"
      cat ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt ${internalCaBundle} > "$out/etc/ssl/certs/ca-certificates.crt"
      cp "$out/etc/ssl/certs/ca-certificates.crt" "$out/etc/ssl/certs/ca-bundle.crt"
    '';
    config = {
      Entrypoint = ["/bin/plugin-git"];
      WorkingDir = "/";
      Env = [
        "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt"
        "GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt"
      ];
    };
  };

  # Woodpecker supplies args ["mkdir", "-p", workDir] and no command.
  # Keep a distinct image ID from any kubelet-managed BusyBox pulls.
  workspaceInit = pkgs.dockerTools.buildImage {
    name = "localhost/woodpecker-workspace-init";
    tag = pkgs.mmell.lib.data.cluster.localTags.workspaceInit;
    copyToRoot = pkgs.runCommand "woodpecker-workspace-root" {} ''
      install -Dm755 ${pkgs.pkgsStatic.coreutils.override {singleBinary = false;}}/bin/mkdir "$out/bin/mkdir"
    '';
    config = {
      User = "${toString uid}:${toString gid}";
      Env = ["PATH=/bin"];
    };
  };

  ciWorker = ciWorkerImage;

  dotfilesCiNix = pkgs.dockerTools.buildLayeredImageWithNixDb {
    name = "localhost/dotfiles-ci-nix";
    # Bump this tag whenever the image runtime contents or filesystem metadata
    # change; k3s/containerd may keep serving an existing node-local tag.
    tag = pkgs.mmell.lib.data.cluster.localTags.ci;

    contents = with pkgs; [
      alejandra
      bashInteractive
      cacert
      coreutils-full
      curl
      diffutils
      dockerTools.usrBinEnv
      file
      findutils
      gawk
      gitMinimal
      gnugrep
      gnused
      gnutar
      gzip
      jq
      nix
      openssh
      openssl
      patch
      pkg-config
      skopeo
      treefmt
      util-linux
      which
      xz
    ];

    inherit uid;
    inherit gid;
    uname = "ci";
    gname = "ci";

    config = {
      Cmd = ["/bin/bash"];
      User = "ci";
      WorkingDir = "/workspace";
      Env = [
        "PATH=/bin"
        "USER=ci"
        "HOME=/tmp"
        "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
        "GIT_SSL_CAINFO=/etc/ssl/certs/ca-bundle.crt"
        "NIX_PATH=nixpkgs=flake:nixpkgs"
      ];
    };

    fakeRootCommands = ''
      mkdir -p etc/nix etc/ssl/certs tmp workspace nix/var/log/nix/drvs nix/var/nix/gcroots/per-user/ci nix/var/nix/profiles/per-user/ci nix/var/nix/temproots
      chmod 1777 tmp
      chown ${toString uid}:${toString gid} workspace
      chown ${toString uid}:${toString gid} nix/store
      chown ${toString uid}:${toString gid} nix/store/.links
      chown -R ${toString uid}:${toString gid} nix/var
      cat > etc/passwd <<EOF
      root:x:0:0:root:/root:/bin/bash
      ci:x:${toString uid}:${toString gid}:ci:/tmp:/bin/bash
      nobody:x:65534:65534:nobody:/var/empty:/bin/false
      EOF
      cat > etc/group <<EOF
      root:x:0:
      ci:x:${toString gid}:
      nobody:x:65534:
      EOF
      cat > etc/nsswitch.conf <<EOF
      passwd: files
      group: files
      hosts: files dns
      EOF
      cp -L --remove-destination ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt etc/ssl/certs/ca-bundle.crt
      cp -L --remove-destination ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt etc/ssl/certs/ca-certificates.crt
      cat > etc/nix/nix.conf <<EOF
      experimental-features = nix-command flakes
      sandbox = false
      build-users-group =
      max-jobs = 1
      cores = 2
      EOF
    '';
  };
}
