# Both the coordinator and cluster consume identity from the final OCI index.
{
  pkgs,
  images,
}: let
  inherit (pkgs) lib;
  inherit (pkgs.mmell.lib.data.cluster) woodpecker localTags;
  endpoints = import ./registry-endpoints.nix;
  tags =
    {
      workspaceInit = "localhost/woodpecker-workspace-init:${localTags.workspaceInit}";
      pluginGitInternalCa = "localhost/woodpecker-plugin-git:${localTags.pluginGitInternalCa}";
      dotfilesCiNix = "localhost/dotfiles-ci-nix:${localTags.ci}";
      ciWorker = "localhost/ci-worker-base:latest";
    }
    // lib.mapAttrs (_: pin: "${pin.imageName}:${pin.finalImageTag}") woodpecker;
  repository = name: lib.removePrefix "docker.io/" (lib.removePrefix "localhost/" (builtins.head (lib.splitString ":" tags.${name})));
  layouts =
    lib.mapAttrs (name: sourceTag:
      import ../../../lib/common/cluster/static-oci/image.nix ({
          inherit pkgs sourceTag;
        }
        // (
          if name == "ciWorker"
          then {stream = images.${name};}
          else {archive = images.${name};}
        )))
    tags;
in {
  repositories = lib.mapAttrs' (name: lib.nameValuePair (repository name)) layouts;
  refs =
    lib.mapAttrs (name: layout:
      pkgs.runCommand "${name}-oci-reference" {} ''
        ${pkgs.jq}/bin/jq -er '
          .manifests | select(length == 1) | .[0].digest |
          select(test("^sha256:[0-9a-f]{64}$")) | "${endpoints.images}/${repository name}@" + .
        ' ${layout}/index.json > "$out"
      '')
    layouts;
}
