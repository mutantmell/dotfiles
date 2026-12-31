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
  # The coordinator needs the clone and toolchain references without a worker disk.
  coordinator = import ../../hosts/erebonia/k3s/registry-images.nix {
    inherit pkgs;
    archives = {inherit (archives) pluginGitInternalCa dotfilesCiNix;};
  };
  environment = images: import ../../hosts/erebonia/k3s/woodpecker-environment.nix {inherit pkgs images;};
in
  assert (environment coordinator.images).drvPath == (environment publications.images).drvPath; {
    module = import ../../hosts/erebonia/k3s/delivery.nix {inherit pkgs publications;};
    refs = builtins.mapAttrs (_: image: image.reference) publications.images;
  }
