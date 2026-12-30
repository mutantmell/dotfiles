# Use the host delivery module without building the multi-GB worker disk.
{pkgs}: let
  inherit (pkgs.mmell.lib.data.cluster) woodpecker localTags;
  archive = name: tag:
    pkgs.dockerTools.buildImage {
      inherit name tag;
      copyToRoot = pkgs.writeTextDir "image" name;
    };
  archives =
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
  publications = import ../../hosts/erebonia/k3s/registry-images.nix {inherit pkgs archives;};
  # The coordinator needs only the clone plugin, even without a worker disk.
  cloneOnly = import ../../hosts/erebonia/k3s/registry-images.nix {
    inherit pkgs;
    archives = {inherit (archives) pluginGitInternalCa;};
  };
in
  assert cloneOnly.images.pluginGitInternalCa.reference.drvPath == publications.images.pluginGitInternalCa.reference.drvPath; {
    module = import ../../hosts/erebonia/k3s/delivery.nix {inherit pkgs publications;};
    refs = builtins.mapAttrs (_: image: image.reference) publications.images;
  }
