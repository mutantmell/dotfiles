{
  config,
  pkgs,
  lib,
  ...
}: let
  net = pkgs.mmell.lib.data.network;
  inherit (net.forHost "erebonia") host;
  inherit (pkgs.mmell.lib.data) pki;

  # ── apiserver OIDC against the foundational Authelia (open decision #1) ──────
  # Auth for the cluster is the operator's existing identity: `kubectl
  # oidc-login` against Authelia on messeldam (the tier-1 IdP — NOT moved into
  # the cluster; see foundational-identity-resilience-plan). This is the
  # prerequisite for the workloads plan's Phase A (DevPod), whose auth model is
  # "the operator's existing k8s access". The on-disk x509 admin kubeconfig stays
  # the break-glass path, so a wrong/unreachable issuer degrades to "OIDC login
  # doesn't work" rather than locking the cluster out.
  #
  # The issuer string must match Authelia's `iss` exactly — same host step-ca
  # already discovers against (basel/.../step-ca.nix configurationEndpoint).
  oidcIssuer = "https://authelia.internal.mutantmell.net";
  oidcClientId = "kubernetes";

  # Authelia's portal TLS is step-ca-issued; the apiserver does not get the
  # host's system trust store, so point oidc-ca-file at the step-ca root+
  # intermediate bundle (public certs — a plain /nix/store path is fine). Mirrors
  # the inline caBundle cert-manager uses for the same ACME endpoint.
  oidcCaBundle = pkgs.runCommand "authelia-oidc-ca-bundle" {} ''
    cat ${pki.root} ${pki.intermediate} > $out
  '';

  # Keep live k3s state across root resets. Recover the platform from
  # configuration and keys. Durable workloads own their off-host backups.
  #
  # Use a symlink at the default path
  # because the NixOS k3s module hardcodes the auto-apply dirs to the default
  # (`manifestDir = /var/lib/rancher/k3s/server/manifests`, chart/image/
  # containerd-template likewise) with no dataDir option. `--data-dir` moved
  # where k3s *reads* but not where the module *writes*, so RuntimeClass/HelmChart
  # manifests landed in an ignored dir. With k3s on its default path and that
  # path symlinked onto the persistent subvolume, the module's writes and k3s'
  # reads coincide, and the data still lives on the persistent subvolume.
  # Recreate the symlink via tmpfiles on boot so it survives a root reset.
  dataDir = "/persist/k3s";
in {
  imports = [
    ./runtimes.nix
    # Flake-owned control-plane CAs (adopted from erebonia's initialized cluster;
    # seeded into server/tls if absent so a rebuild reproduces the same trust).
    ./ca-adoption.nix
    ./flux.nix
  ];

  services.flux.sops.ageKeyFile = "/persist/var/lib/sops-flux/age.key";

  # ── Datastore subvolume + default-path symlink ──────────────────────────────
  # `v` creates a btrfs subvolume (falls back to a plain dir on non-btrfs).
  # `L+` points the default data dir at it (replacing any pre-existing path).
  # Both run at tmpfiles-setup, before k3s.service.
  systemd.tmpfiles.rules = [
    "v ${dataDir} 0700 root root - -"
    "L+ /var/lib/rancher/k3s - - - - ${dataDir}"
  ];

  # ── k3s control plane (all-in-one server) ──────────────────────────────────
  # role = "server" with the agent included (no --disable-agent): this single
  # node is both control plane and worker. Bundled sqlite (kine) datastore; no
  # clusterInit (that flips to embedded etcd / HA — deferred, see the plan's
  # "Deferred — multi-node & HA").
  services.k3s = {
    enable = true;
    role = "server";
    package = pkgs.mmell.k3s;
    images = [config.services.k3s.package.airgap-images];
    extraFlags = [
      # No --data-dir: k3s uses the default /var/lib/rancher/k3s, which tmpfiles
      # symlinks onto the persistent subvolume (see the dataDir comment above).
      # apiserver cert SANs so `kubectl` works by hostname/IP from a lab/trusted
      # VLAN workstation, not only via localhost. 127.0.0.1/localhost are SANs
      # by default.
      "--tls-san=erebonia"
      "--tls-san=erebonia.internal"
      "--tls-san=${host.ipv4}"
      "--tls-san=${host.ipv6}"
      # group-readable kubeconfig at /etc/rancher/k3s/k3s.yaml for the operator
      # to copy out (rewrite server: https://erebonia.internal:6443 on the
      # workstation copy). This stays the x509 break-glass path alongside OIDC.
      "--write-kubeconfig-mode=0640"

      # OIDC authentication against Authelia (see the let-block notes). usernames
      # and groups are namespaced with an `oidc:` prefix so they can never
      # collide with the cluster's built-in/x509 subjects; the cluster-admin
      # binding below is keyed on the resulting `oidc:k8s-admins` group.
      "--kube-apiserver-arg=oidc-issuer-url=${oidcIssuer}"
      "--kube-apiserver-arg=oidc-client-id=${oidcClientId}"
      "--kube-apiserver-arg=oidc-username-claim=preferred_username"
      "--kube-apiserver-arg=oidc-username-prefix=oidc:"
      "--kube-apiserver-arg=oidc-groups-claim=groups"
      "--kube-apiserver-arg=oidc-groups-prefix=oidc:"
      "--kube-apiserver-arg=oidc-ca-file=${oidcCaBundle}"
    ];
  };

  # ── Host firewall ──────────────────────────────────────────────────────────
  # The common firewall module enables nftables on Erebonia. The CNI
  # interfaces must be trusted so pod→host traffic (pods reaching the apiserver
  # ClusterIP, cluster DNS, etc.) bypasses the default-drop input policy.
  # `extraInputRules` is a `lines` option and merges (concatenates) with the
  # SSH-tightening rules already defined in hosts/erebonia/microvm/default.nix.
  #
  # apiserver :6443 is the cluster root-of-trust. Scope it to the operator
  # kubectl source zones only: trusted (VLAN 20, a curated/locked-down set) and
  # lab (VLAN 21). NOT management (erebonia's own zone) — host-local kubectl
  # uses loopback (always allowed), and no other mgmt host needs the kube API.
  # NOT untrusted (VLAN 30), where the bulk of devices live. Network reach still
  # requires a client cert/token to actually authenticate.
  networking.firewall = {
    trustedInterfaces = ["cni0" "flannel.1"];
    extraInputRules = ''
      ip saddr { ${net.networks.trusted.subnet4}, ${net.networks.lab.subnet4} } tcp dport 6443 accept
      ip6 saddr { ${net.networks.trusted.subnet6}, ${net.networks.lab.subnet6} } tcp dport 6443 accept
    '';
  };

  # ── OIDC cluster-admin binding ──────────────────────────────────────────────
  # Members of the lldap `k8s-admins` group (seeded in messeldam's lldap.nix)
  # arrive as the `oidc:k8s-admins` group (oidc-groups-prefix above) and are
  # granted the built-in cluster-admin ClusterRole. Group-keyed, so adding/
  # removing operators is an lldap membership change — no cluster edit. Auto-
  # applied from the k3s server manifests dir for access during Flux recovery.
  services.k3s.manifests.oidc-admin-rbac.content = [
    {
      apiVersion = "rbac.authorization.k8s.io/v1";
      kind = "ClusterRoleBinding";
      metadata.name = "oidc-k8s-admins";
      roleRef = {
        apiGroup = "rbac.authorization.k8s.io";
        kind = "ClusterRole";
        name = "cluster-admin";
      };
      subjects = [
        {
          apiGroup = "rbac.authorization.k8s.io";
          kind = "Group";
          name = "oidc:k8s-admins";
        }
      ];
    }
  ];

  # `kubectl`/`crictl` on the host point at the bundled kubeconfig by default.
  # verify-flux projects the deployed Helm identity locally before sending it over SSH.
  environment.systemPackages = [pkgs.kubectl pkgs.jq];
  environment.sessionVariables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
}
