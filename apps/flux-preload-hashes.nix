# Print a replacement preloadHashes block only after all downloads succeed.
{pkgs}: let
  inherit (import ../tests/lib/flux-images.nix {inherit pkgs;}) images fetchPreload defaultPolicy;
  refresh = name: image: ''
    out="$tmp/${name}"
    ${fetchPreload image}
    hash=$(nix hash path "$out")
    printf '  %s = "%s";\n' ${pkgs.lib.escapeShellArg name} "$hash" >> "$tmp/hashes"
  '';
  script = pkgs.writeShellApplication {
    name = "flux-preload-hashes";
    runtimeInputs = [pkgs.coreutils pkgs.skopeo pkgs.nix];
    text = ''
      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT
      userPolicy="''${XDG_CONFIG_HOME:-$HOME/.config}/containers/policy.json"
      policy=()
      if [[ $# == 2 && $1 == --policy ]]; then
        policy=(--policy "$2")
      elif [[ $# != 0 ]]; then
        echo 'Usage: flux-preload-hashes [--policy PATH]' >&2
        exit 2
      elif [[ ! -e $userPolicy && ! -e /etc/containers/policy.json ]]; then
        policy=(--policy ${defaultPolicy})
      fi
      {
        ${pkgs.lib.concatStringsSep "\n" (pkgs.lib.mapAttrsToList refresh images)}
      } >&2
      echo 'preloadHashes = {'
      cat "$tmp/hashes"
      echo '};'
    '';
  };
in {
  type = "app";
  program = "${script}/bin/flux-preload-hashes";
}
