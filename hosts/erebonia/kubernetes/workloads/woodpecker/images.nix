# Consumer references and registry exports must identify the same converted bytes.
# Keep entries lazy so the coordinator can select just the clone plugin.
{
  pkgs,
  nixpkgs ? null,
  images ? import ./archives.nix {inherit pkgs nixpkgs;},
}: let
  inherit (pkgs) lib;
  registry = (import ../../../k3s/registry-endpoints.nix).images;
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
      import ../../../../../lib/common/cluster/static-oci/image.nix (removeAttrs entry ["repository"] // {inherit pkgs;}))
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
    repositories = lib.mapAttrs' (name: lib.nameValuePair entries.${name}.repository) layouts;
    inherit refs;
    # Export the Git checkout image with the internal CA. Kyverno admits
    # this digest on Erebonia. Saint-Arkh decides whether to trust it with Git credentials.
    clonePlugin = refs.pluginGitInternalCa;
    # Approved quoted occurrences in Flux-managed manifests.
    bindings = {
      "build-policies/policies.yaml" = {
        workspaceInit = 2;
        agent = 1;
        pluginGit = 1;
        pluginGitInternalCa = 1;
        dotfilesCiNix = 1;
      };
      "woodpecker-agent/agent.yaml".agent = 1;
      "woodpecker-worker/worker.yaml".ciWorker = 1;
    };
  }
