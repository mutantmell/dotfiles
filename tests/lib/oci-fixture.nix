# Use the host delivery module without building the multi-GB worker disk.
{pkgs}: let
  inherit (pkgs.mmell.lib.data.cluster) woodpecker localTags;
  archive = name: tag:
    pkgs.dockerTools.buildImage {
      inherit name tag;
      copyToRoot = pkgs.writeTextDir "image" name;
    };
  images =
    (builtins.mapAttrs (_: pin: archive pin.imageName pin.finalImageTag) woodpecker)
    // {
      workspaceInit = archive "localhost/woodpecker-workspace-init" localTags.workspaceInit;
      pluginGitInternalCa = archive "localhost/woodpecker-plugin-git" localTags.pluginGitInternalCa;
      dotfilesCiNix = archive "localhost/dotfiles-ci-nix" localTags.ci;
      ciWorker = pkgs.dockerTools.streamLayeredImage {
        name = "localhost/ci-worker-base";
        tag = "latest";
        contents = [pkgs.hello];
      };
    };
  catalog = import ../../hosts/erebonia/artifacts {inherit pkgs images;};
  # Saint-Arkh must be able to select the same clone reference without
  # evaluating any other image, in particular the worker disk.
  cloneOnly = import ../../hosts/erebonia/artifacts {
    inherit pkgs;
    images = {inherit (images) pluginGitInternalCa;};
  };
in
  assert cloneOnly.refs.pluginGitInternalCa.drvPath == catalog.refs.pluginGitInternalCa.drvPath; {
    module = import ../../hosts/erebonia/k3s/delivery.nix {inherit pkgs catalog;};
    inherit (catalog) refs;
  }
