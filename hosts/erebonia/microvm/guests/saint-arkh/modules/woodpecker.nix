{
  config,
  pkgs,
  ...
}: let
  # Workflow labels select agents. The only image input here is for Git checkout.
  # The agent runs the plugin, so localhost refers to the Erebonia node.
  inherit (import ../../../../k3s/registry-images.nix {inherit pkgs;}) images;
  cloneEnv = pkgs.runCommand "woodpecker-clone.env" {} ''
    ref=$(cat ${images.pluginGitInternalCa.reference})
    # The server chooses the fallback for workflows without a clone step
    # and which plugins may receive Git credentials. The local KVM backend
    # uses the separate plugin-git executable.
    [[ $ref =~ ^localhost:5000/woodpecker-plugin-git@sha256:[0-9a-f]{64}$ ]] || exit 1
    echo "WOODPECKER_DEFAULT_CLONE_PLUGIN=$ref" > "$out"
    echo "WOODPECKER_PLUGINS_TRUSTED_CLONE=$ref,plugin-git" >> "$out"
  '';
in {
  services.woodpecker-server = {
    enable = true;
    environment = {
      WOODPECKER_HOST = "https://woodpecker.internal";
      WOODPECKER_SERVER_ADDR = "127.0.0.1:8000";
      WOODPECKER_GRPC_ADDR = ":9000";
      WOODPECKER_ADMIN = "mutantmell";
      WOODPECKER_OPEN = "true";
      # Keep registration open for approved Forgejo SSO users, but do not allow
      # arbitrary Forgejo accounts to gain Woodpecker access when projects use
      # Internal visibility. This is the homelab/domain org; the dotfiles repo itself
      # can remain under the mutantmell user account via WOODPECKER_REPO_OWNERS.
      WOODPECKER_ORGS = "mutantmell-net";
      WOODPECKER_REPO_OWNERS = "mutantmell";
      WOODPECKER_FORGEJO = "true";
      WOODPECKER_FORGEJO_URL = "https://forgejo.internal";
    };
    environmentFile = [config.sops.templates."woodpecker-server.env".path cloneEnv];
  };

  services.nginx = {
    enable = true;
    recommendedTlsSettings = true;
    recommendedProxySettings = true;
    virtualHosts."woodpecker.internal" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
        proxyPass = "http://127.0.0.1:8000";
        proxyWebsockets = true;
      };
    };
  };
}
