{
  config,
  pkgs,
  inputs,
  ...
}: let
  agentNamespace = "woodpecker-system";
  images = import ./woodpecker-images.nix {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  };
  agentSecretName = "woodpecker-agent-secret";
  agentSecretKey = "WOODPECKER_AGENT_SECRET";
  agentSecretFile = config.sops.secrets.${agentSecretName}.path;

  delivery = import ../../../lib/common/cluster/local-images/delivery.nix {
    inherit pkgs images;
    inherit (config.services.flux) git;
  };
in {
  services.k3s.manifests = delivery.manifests;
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

  sops.secrets.${agentSecretName} = {
    sopsFile = ../secrets/k3s-ca.yaml;
    key = agentSecretName;
    mode = "0400";
    restartUnits = ["woodpecker-agent-k8s-secret.service"];
  };

  systemd.services.woodpecker-agent-k8s-secret = {
    description = "Apply Woodpecker agent shared secret to k3s";
    wantedBy = ["multi-user.target"];
    after = ["k3s.service" "sops-install-secrets.service"];
    wants = ["k3s.service" "sops-install-secrets.service"];
    path = [pkgs.coreutils pkgs.kubectl];
    environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    script = ''
      set -euo pipefail

      for _ in $(seq 1 60); do
        if kubectl get namespace ${agentNamespace} >/dev/null 2>&1; then
          break
        fi
        sleep 2
      done
      kubectl get namespace ${agentNamespace} >/dev/null

      kubectl -n ${agentNamespace} create secret generic ${agentSecretName} \
        --from-file=${agentSecretKey}=${agentSecretFile} \
        --dry-run=client \
        -o yaml \
        | kubectl apply -f -
    '';
    serviceConfig = {
      Type = "oneshot";
      Restart = "on-failure";
      RestartSec = 15;
      TimeoutStartSec = 180;
    };
  };
}
