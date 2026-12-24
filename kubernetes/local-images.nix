{
  pkgs,
  images,
}: let
  inherit (pkgs.mmell.lib.data.cluster) localTags;
  tags = {
    pluginGitInternalCa = "localhost/woodpecker-plugin-git:${localTags.pluginGitInternalCa}";
    dotfilesCiNix = "localhost/dotfiles-ci-nix:${localTags.ci}";
    ciWorker = "localhost/ci-worker-base:latest";
  };
  # Tags are temporary import handles only. Bind consumers to the actual
  # archive bytes at build time without import-from-derivation.
  refs =
    builtins.mapAttrs (name: tag:
      pkgs.runCommand "${name}-reference" {} ''
        set -o pipefail
        ${
          if name == "ciWorker"
          then images.${name}
          else "cat ${images.${name}}"
        } | ${pkgs.python3}/bin/python ${./archive-ref.py} ${tag} > "$out"
      '')
    tags;
in {
  inherit refs tags;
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
