# The CNI gateway appears after k3s starts. Bind the source listener early,
# require a dedicated client certificate and keep workload images on loopback.
{
  pkgs,
  bundle,
  repositories,
}: {config, ...}: let
  inherit (pkgs) lib;
  dir = "/run/static-oci";
  endpoints = import ./registry-endpoints.nix;
  registry = endpoints.images;
  certSecretName = "nixos-oci-tls";
  vhost = addresses: port: client: exports:
    lib.mkMerge [
      (import ../../../lib/common/cluster/static-oci {
        inherit pkgs;
        repositories = exports;
      })
      {
        onlySSL = true;
        listen =
          map (addr: {
            inherit addr port;
            ssl = true;
          })
          addresses;
        sslCertificate = "${dir}/server.crt";
        sslCertificateKey = "${dir}/server.key";
        extraConfig = ''
          ssl_client_certificate ${dir}/${client}.crt;
          ssl_verify_client on;
        '';
      }
    ];
  tls = {
    requires = ["static-oci-pki.service"];
    after = ["static-oci-pki.service"];
  };
in {
  services.flux.oci = {
    enable = true;
    inherit certSecretName;
    url = endpoints.source;
    layout = bundle;
    pruneInfrastructure = true;
    infrastructurePath = "./hosts/erebonia/kubernetes/infrastructure";
  };
  services.nginx = {
    enable = true;
    virtualHosts = {
      flux-source = vhost ["0.0.0.0"] endpoints.sourcePort "client" {"clusters/erebonia" = bundle;};
      local-images = vhost (["127.0.0.1"] ++ lib.optional config.networking.enableIPv6 "[::1]") endpoints.imagePort "runtime" repositories;
    };
  };
  environment.etc."rancher/k3s/registries.yaml".text = builtins.toJSON {
    mirrors."${registry}".endpoint = ["https://${registry}"];
    configs."${registry}".tls = {
      ca_file = "${dir}/server.crt";
      cert_file = "${dir}/runtime.crt";
      key_file = "${dir}/runtime.key";
    };
  };
  systemd.services = {
    nginx = tls;
    k3s =
      tls
      // {
        restartTriggers = [config.environment.etc."rancher/k3s/registries.yaml".source];
        # Older generations recreate their links on rollback.
        preStart = "${pkgs.bash}/bin/bash ${./retire-manifests.sh} --retire";
      };
    # Keep the same keys across generation switches. Regenerate on every boot.
    static-oci-pki = {
      path = [pkgs.openssl];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        UMask = "0077";
      };
      script = ''
        set -eu
        if test -d ${dir}; then
          cd ${dir}
          trap 'echo "Invalid static OCI identities. Reboot to regenerate them." >&2' ERR
          openssl verify -CAfile server.crt -verify_ip ${endpoints.gateway} server.crt
          openssl verify -CAfile server.crt -verify_hostname localhost server.crt
          for name in server client runtime; do
            cert=$(openssl x509 -in "$name.crt" -noout -pubkey)
            key=$(openssl pkey -in "$name.key" -pubout -passin pass:)
            test "$cert" = "$key"
          done
          exit 0
        fi
        tmp=$(mktemp -d /run/static-oci.XXXXXX)
        trap 'rm -rf "$tmp"' EXIT
        cd "$tmp"
        for name in server client runtime; do
          ext=extendedKeyUsage=clientAuth
          if test "$name" = server; then ext=subjectAltName=IP:${endpoints.gateway},DNS:localhost; fi
          openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
            -keyout "$name.key" -out "$name.crt" -subj "/CN=$name" -addext "$ext"
        done
        chgrp nginx . server.key *.crt
        chmod 0750 .
        chmod 0640 server.key *.crt
        mv -T "$tmp" ${dir}
      '';
    };
    # Never put the client key in an AddOn, an activation script or the store.
    flux-oci-tls = {
      wantedBy = ["multi-user.target"];
      after = ["k3s.service" "static-oci-pki.service"];
      requires = ["static-oci-pki.service"];
      wants = ["k3s.service"];
      path = [pkgs.kubectl];
      environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      serviceConfig = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = 15;
        TimeoutStartSec = 90;
      };
      script = ''
        set -eo pipefail
        cd ${dir}
        # Errors from the API server may contain submitted Secret fields.
        if ! kubectl -n flux-system create secret generic ${certSecretName} \
          --from-file=ca.crt=server.crt --from-file=tls.crt=client.crt --from-file=tls.key=client.key \
          --dry-run=client -o json 2>/dev/null |
          kubectl apply --server-side --field-manager=flux-oci-tls -f - 2>/dev/null; then
          echo "Failed to provision Flux OCI client identity" >&2
          exit 1
        fi
      '';
    };
  };
  systemd.timers.flux-oci-tls = {
    wantedBy = ["timers.target"];
    timerConfig.OnUnitInactiveSec = "15min";
  };
}
