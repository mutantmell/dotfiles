# Use the host delivery module without building the multi-GB worker disk.
{
  pkgs,
  self,
}: let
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
in {
  module = import ../../hosts/erebonia/k3s/delivery.nix {inherit pkgs images self;};
  inherit (import ../../hosts/erebonia/k3s/woodpecker-oci.nix {inherit pkgs images;}) refs;
}
