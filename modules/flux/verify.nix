{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (config.services.flux) verify operator oci;
  seconds = default: description:
    lib.mkOption {
      inherit default description;
      type = lib.types.ints.positive;
    };
  expected = pkgs.writeText "flux-verify.json" (builtins.toJSON {
    chart = {inherit (operator.chart) version hash;};
    image = "${operator.operatorImage.repository}:${operator.operatorImage.tag}";
    distribution = operator.distribution.version;
    source =
      if oci.enable
      then config.services.k3s.manifests.flux-root.source
      else null;
    inherit (verify) intervalSeconds timeoutSeconds;
  });
in {
  options.services.flux.verify = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = operator.enable;
      defaultText = lib.literalExpression "config.services.flux.operator.enable";
      description = "Check the Flux bootstrap and selected generation through systemd.";
    };
    intervalSeconds = seconds 15 "Seconds between verification attempts after activation.";
    timeoutSeconds = seconds 900 "Seconds to allow the selected bootstrap and source revision to converge after activation.";
  };

  config = lib.mkIf (operator.enable && verify.enable) {
    # Live switches start all active targets again, including when reactivating
    # the same generation. This oneshot must return immediately and go inactive
    # so the next start of multi-user.target triggers another verification.
    systemd.services.flux-verify-dispatch = {
      description = "Schedule verification of the activated Flux bootstrap";
      wantedBy = ["multi-user.target"];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "-${pkgs.systemd}/bin/systemctl --no-block restart flux-verify.service";
      };
    };

    # Only the dispatcher restarts the verifier. A direct restart by
    # switch-to-configuration would wait on the switch's own lock.
    systemd.services.flux-verify = {
      description = "Verify Flux bootstrap and generation convergence";
      restartIfChanged = false;
      path = [pkgs.kubectl];
      environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.python3}/bin/python3 -u ${./verify.py} ${expected}";
        # The verifier starts its own deadline after activation finishes.
        TimeoutStartSec = "infinity";
        RuntimeDirectory = "flux-verify";
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        PrivateTmp = true;
      };
      environment.HOME = "/run/flux-verify";
    };
  };
}
