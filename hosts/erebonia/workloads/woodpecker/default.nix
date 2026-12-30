# Consumer references and registry exports must identify the same converted bytes.
# Keep entries lazy so the coordinator can select just the clone plugin.
{
  pkgs,
  nixpkgs ? null,
  images ? import ./images.nix {inherit pkgs nixpkgs;},
}: let
  inherit (pkgs) lib;
  registry = (import ../../artifacts/registry-endpoints.nix).images;
  inherit (pkgs.mmell.lib.data.cluster) woodpecker localTags;
  local = repository: tag: archive: {
    inherit repository archive;
    sourceTag = "localhost/${repository}:${tag}";
  };
  upstream = name: let
    pin = woodpecker.${name};
  in {
    repository = lib.removePrefix "docker.io/" pin.imageName;
    sourceTag = "${pin.imageName}:${pin.finalImageTag}";
    archive = images.${name};
  };
  entries = {
    agent = upstream "agent";
    pluginGit = upstream "pluginGit";
    workspaceInit = local "woodpecker-workspace-init" localTags.workspaceInit images.workspaceInit;
    pluginGitInternalCa = local "woodpecker-plugin-git" localTags.pluginGitInternalCa images.pluginGitInternalCa;
    dotfilesCiNix = local "dotfiles-ci-nix" localTags.ci images.dotfilesCiNix;
    ciWorker = {
      repository = "ci-worker-base";
      sourceTag = "localhost/ci-worker-base:latest";
      stream = images.ciWorker;
    };
  };
  layouts =
    lib.mapAttrs (_: entry:
      import ../../../../lib/common/cluster/static-oci/image.nix (removeAttrs entry ["repository"] // {inherit pkgs;}))
    entries;
  refs =
    lib.mapAttrs (name: layout:
      pkgs.runCommand "${name}-oci-reference" {
        imagePrefix = "${registry}/${entries.${name}.repository}@";
      } ''
        ${pkgs.jq}/bin/jq -er --arg prefix "$imagePrefix" '
          .manifests | select(length == 1) | .[0].digest |
          select(test("^sha256:[0-9a-f]{64}$")) | $prefix + .
        ' ${layout}/index.json > "$out"
      '')
    layouts;
in
  assert lib.assertMsg (lib.allUnique (map (entry: entry.repository) (builtins.attrValues entries)))
  "Every Woodpecker image must have a unique OCI repository"; {
    artifacts.repositories = lib.mapAttrs' (name: lib.nameValuePair entries.${name}.repository) layouts;
    kubernetes = {
      inherit refs;
      bindings = lib.importJSON ./bindings.json;
    };
    coordinator.clonePlugin = refs.pluginGitInternalCa;
  }
