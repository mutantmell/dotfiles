{
  config,
  pkgs,
  inputs,
  ...
}: let
  images = import ./woodpecker-images.nix {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  };

  delivery = import ../../../lib/common/cluster/local-images/delivery.nix {
    inherit pkgs images;
    inherit (config.services.flux) git;
  };
in {
  # k3s imports these Woodpecker platform image archives from the Nix store
  # before the agent starts. The manifests use the same image names, so
  # steady-state CI does not depend on registry pull credentials for these
  # images.
  services.k3s.images = [
    images.agent
    images.pluginGit
    images.pluginGitInternalCa
    images.workspaceInit
    images.dotfilesCiNix
  ];

  systemd.services.k3s.restartTriggers = [
    images.dotfilesCiNix
    images.ciWorker
  ];

  systemd.services.woodpecker-ci-import-images = {
    description = "Import Woodpecker CI images into k3s containerd";
    wantedBy = ["multi-user.target"];
    after = ["k3s.service"];
    wants = ["k3s.service"];
    restartTriggers = [
      images.agent
      images.pluginGit
      images.pluginGitInternalCa
      images.workspaceInit
      images.dotfilesCiNix
      images.ciWorker
    ];
    path = [config.services.k3s.package pkgs.coreutils pkgs.gnugrep];
    script = ''
      set -euo pipefail

      for _ in $(seq 1 30); do
        if k3s crictl images >/dev/null 2>&1; then
          break
        fi
        sleep 2
      done
      k3s crictl images >/dev/null

      ${delivery.publish}
    '';
    serviceConfig = {
      Type = "oneshot";
      Restart = "on-failure";
      RestartSec = 15;
      # The CI worker KubeVirt containerDisk is multi-GB; importing it into
      # containerd can exceed five minutes on activation.
      TimeoutStartSec = 1800;
    };
  };
}
