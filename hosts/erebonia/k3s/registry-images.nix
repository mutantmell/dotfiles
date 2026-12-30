# One publication per repository. Consumers can select a single reference
# without evaluating unrelated archives or the worker disk.
{
  pkgs,
  nixpkgs ? null,
  archives ? import ./woodpecker-images.nix {inherit pkgs nixpkgs;},
}: let
  inherit (pkgs) lib;
  inherit (pkgs.mmell.lib.data.cluster) woodpecker localTags;
  registry = (import ./registry-endpoints.nix).images;
  publish = args: import ../../../lib/common/cluster/static-oci/image.nix (args // {inherit pkgs registry;});
  upstream = name: let
    pin = woodpecker.${name};
  in
    publish {
      repository = lib.removePrefix "docker.io/" pin.imageName;
      sourceTag = "${pin.imageName}:${pin.finalImageTag}";
      archive = archives.${name};
    };
  local = repository: tag: archive:
    publish {
      inherit repository archive;
      sourceTag = "localhost/${repository}:${tag}";
    };
  images = {
    agent = upstream "agent";
    pluginGit = upstream "pluginGit";
    workspaceInit = local "woodpecker-workspace-init" localTags.workspaceInit archives.workspaceInit;
    pluginGitInternalCa = local "woodpecker-plugin-git" localTags.pluginGitInternalCa archives.pluginGitInternalCa;
    dotfilesCiNix = local "dotfiles-ci-nix" localTags.ci archives.dotfilesCiNix;
    ciWorker = publish {
      repository = "ci-worker-base";
      sourceTag = "localhost/ci-worker-base:latest";
      stream = archives.ciWorker;
    };
  };
in {
  inherit images;
  repositories = assert lib.assertMsg (lib.allUnique (map (image: image.repository) (builtins.attrValues images)))
  "Every published image must have a unique OCI repository";
    lib.mapAttrs' (_: image: lib.nameValuePair image.repository image.layout) images;
}
