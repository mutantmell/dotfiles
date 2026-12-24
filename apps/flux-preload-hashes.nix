# Print a replacement preloadHashes block for review after an image pin update.
{pkgs}: let
  inherit (import ../kubernetes {inherit pkgs;}) images fetchPreload;
  script = pkgs.writeShellApplication {
    name = "flux-preload-hashes";
    runtimeInputs = [pkgs.coreutils pkgs.skopeo pkgs.nix];
    text = ''
      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT
      ${pkgs.lib.concatStringsSep "\n" (pkgs.lib.mapAttrsToList (name: image: ''
          out="$tmp/${name}"
          (
            ${fetchPreload image}
          ) >&2
          hash=$(nix hash path "$out")
          printf '  ${name} = "%s";\n' "$hash" >> "$tmp/hashes"
        '')
        images)}
      echo 'preloadHashes = {'
      cat "$tmp/hashes"
      echo '};'
    '';
  };
in {
  type = "app";
  program = "${script}/bin/flux-preload-hashes";
}
