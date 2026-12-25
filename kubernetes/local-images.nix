{
  pkgs,
  images,
}: let
  inherit (pkgs.mmell.lib.data.cluster) localTags woodpecker;
  tags = {
    workspaceInit = "localhost/woodpecker-workspace-init:${localTags.workspaceInit}";
    pluginGitInternalCa = "localhost/woodpecker-plugin-git:${localTags.pluginGitInternalCa}";
    dotfilesCiNix = "localhost/dotfiles-ci-nix:${localTags.ci}";
    ciWorker = "localhost/ci-worker-base:latest";
  };
  # Tags are temporary import handles only. Bind consumers to the actual
  # archive bytes at build time without import-from-derivation.
  source = name:
    if name == "ciWorker"
    then images.${name}
    else "cat ${images.${name}}";
  metadata =
    builtins.mapAttrs (name: tag:
      pkgs.runCommand "${name}-reference" {} ''
        set -o pipefail
        ${source name} | ${pkgs.python3}/bin/python ${./archive-ref.py} ${tag} "$out"
      '')
    (tags // builtins.mapAttrs (_: pin: "${pin.imageName}:${pin.finalImageTag}") woodpecker);
  refs = builtins.mapAttrs (name: _: "${metadata.${name}}/ref") tags;
in {
  inherit refs tags;
  stream = name: "${source name} | ${pkgs.python3}/bin/python ${./stream-oci.py} ${metadata.${name}}";
  manifest = names: items: let
    template = pkgs.writeText "k3s-template.json" (builtins.toJSON {
      apiVersion = "v1";
      kind = "List";
      inherit items;
    });
  in
    pkgs.runCommand "k3s-pinned-manifest.json" {} ''
      cp ${template} "$out"
      chmod u+w "$out"
      ${pkgs.lib.concatMapStrings (name: ''
          substituteInPlace "$out" --replace-fail '@${name}@' "$(cat ${refs.${name}})"
        '')
        names}
    '';
}
