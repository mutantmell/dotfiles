# Print a replacement preloadHashes block only after all downloads succeed.
{
  pkgs,
  systemPolicy ? "/etc/containers/policy.json",
}: let
  inherit (import ../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) images fetchPreload defaultPolicy;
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
      systemPolicy=${pkgs.lib.escapeShellArg systemPolicy}
      if [[ $# == 2 && $1 == --policy ]]; then
        selected=$2
      elif [[ $# != 0 ]]; then
        echo 'Usage: flux-preload-hashes [--policy PATH]' >&2
        exit 2
      elif [[ -e $userPolicy || -L $userPolicy ]]; then
        selected=$userPolicy
      elif [[ -e $systemPolicy || -L $systemPolicy ]]; then
        selected=$systemPolicy
      else
        selected=${defaultPolicy}
      fi
      if [[ ! -f $selected || ! -r $selected ]]; then
        echo "Cannot read Skopeo signature policy: $selected" >&2
        exit 1
      fi
      policy=(--policy "$selected")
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
