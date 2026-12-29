{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.flux.sops;
  operator = config.services.flux.operator;
in {
  options.services.flux.sops.ageKeyFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "/run/secrets/flux-age-key";
    description = ''
      Absolute runtime path to a dedicated age identity for Flux SOPS
      decryption. A non-null value publishes flux-system/sops-age.
      Use a string outside the Nix store. No workload is opted in implicitly.
    '';
  };

  config = lib.mkIf (cfg.ageKeyFile != null) {
    assertions = [
      {
        assertion = operator.enable && builtins.elem "kustomize-controller" operator.components;
        message = "Flux SOPS requires Flux Operator with kustomize-controller.";
      }
      {
        assertion = lib.hasPrefix "/" cfg.ageKeyFile && !lib.hasPrefix "/nix/store/" cfg.ageKeyFile && !builtins.hasContext cfg.ageKeyFile;
        message = "Flux SOPS requires an absolute runtime key path outside the Nix store.";
      }
    ];

    # Only the Operator's namespace is needed. Retry during first install,
    # then periodically repair the Secret after e.g. a datastore restore.
    systemd.services.flux-sops-age = {
      description = "Provision the Flux SOPS decryption identity";
      wantedBy = ["multi-user.target"];
      after = ["k3s.service"];
      wants = ["k3s.service"];
      environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      path = [pkgs.age pkgs.kubectl];
      script = ''
        set -euo pipefail
        key=${lib.escapeShellArg cfg.ageKeyFile}
        if ! age-keygen -y "$key" >/dev/null 2>&1; then
          echo "Could not read the Flux age identity" >&2
          exit 1
        fi
        kubectl get namespace flux-system >/dev/null
        # Keep key material off argv, disk and last-applied annotations.
        if ! kubectl -n flux-system create secret generic sops-age \
          --from-file=identity.agekey="$key" --dry-run=client -o json 2>/dev/null \
          | kubectl apply --server-side --field-manager=flux-sops-bootstrap -f - 2>/dev/null; then
          echo "Could not publish flux-system/sops-age" >&2
          exit 1
        fi
      '';
      serviceConfig = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = 15;
        TimeoutStartSec = 90;
      };
    };
    systemd.timers.flux-sops-age = {
      wantedBy = ["timers.target"];
      timerConfig.OnUnitInactiveSec = "15min";
    };
  };
}
