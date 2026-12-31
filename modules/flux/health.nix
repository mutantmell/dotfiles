{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (config.services.flux) health operator oci;
  seconds = default: description:
    lib.mkOption {
      inherit default description;
      type = lib.types.ints.positive;
    };
  expected = pkgs.writeText "flux-health.json" (builtins.toJSON {
    inherit (operator) components;
    chart = {inherit (operator.chart) version hash;};
    image = "${operator.operatorImage.repository}:${operator.operatorImage.tag}";
    distribution = operator.distribution.version;
    source =
      if oci.enable
      then config.services.k3s.manifests.flux-root.source
      else null;
    inherit (health) graceSeconds convergenceSeconds;
  });
in {
  options.services.flux.health = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = operator.enable;
      defaultText = lib.literalExpression "config.services.flux.operator.enable";
      description = "Periodically report Flux reconciliation failures through systemd.";
    };
    intervalSeconds = seconds 60 "Seconds between health checks.";
    graceSeconds = seconds 600 "Seconds to tolerate transient API, controller and reconciliation failures.";
    convergenceSeconds = seconds 900 "Seconds to allow the selected bootstrap and source revision to converge.";
  };

  config = lib.mkIf (operator.enable && health.enable) {
    systemd.timers.flux-health = {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "${toString health.intervalSeconds}s";
        OnUnitInactiveSec = "${toString health.intervalSeconds}s";
        AccuracySec = "1s";
      };
    };
    # Only the timer starts this check. Never make host activation depend on Flux.
    systemd.services.flux-health = {
      description = "Check Flux reconciliation";
      path = [pkgs.kubectl];
      environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.python3}/bin/python3 ${./health.py} ${expected}";
        TimeoutStartSec = 60;
        RuntimeDirectory = "flux-health";
        RuntimeDirectoryPreserve = "yes";
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        PrivateTmp = true;
      };
      environment.HOME = "/run/flux-health";
    };
  };
}
