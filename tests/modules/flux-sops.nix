# Exercise the deployed controller with a PQ identity created only in the VM.
{pkgs}:
pkgs.testers.runNixOSTest {
  name = "flux-sops";
  nodes.machine = {config, ...}: let
    key = "/run/flux-test.age";
    dir = "/run/proof";
    inherit (import ../../hosts/erebonia/artifacts/registry-endpoints.nix) gateway;
    certSecretName = "proof-ca";
    template = pkgs.writeText "proof-source.json" (builtins.toJSON (import ../../modules/flux/kubernetes/oci-source.nix {
      inherit certSecretName;
      url = "oci://${gateway}:5001/proof";
    }));
  in {
    imports = [../lib/test-minimal-base.nix ./flux-standalone.nix];
    virtualisation = {
      memorySize = 4096;
      cores = 2;
      diskSize = 10240;
    };
    networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
    networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
    services.k3s = {
      enable = true;
      package = pkgs.mmell.k3s;
      images = [config.services.k3s.package.airgap-images];
      disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
      manifests = {
        flux-root.source = "${dir}/root.json";
        flux-infrastructure.content = import ../../modules/flux/kubernetes/infrastructure.nix {infrastructurePath = "./infra";};
      };
    };
    services.flux.sops.ageKeyFile = key;

    # Only the guest can push to the fixture. Flux pulls the digest over TLS.
    services.dockerRegistry.enable = true;
    services.nginx = {
      enable = true;
      virtualHosts.proof = {
        onlySSL = true;
        listen = [
          {
            addr = "0.0.0.0";
            port = 5001;
            ssl = true;
          }
        ];
        sslCertificate = "${dir}/server.crt";
        sslCertificateKey = "${dir}/server.key";
        locations."/v2/" = {
          proxyPass = "http://127.0.0.1:5000";
          extraConfig = "limit_except GET { deny all; }";
        };
      };
    };

    # The recipient is deliberately unknown until the VM boots. Package the
    # encrypted workload, keeping the private age key outside the source tree.
    systemd.services.proof-source = {
      requiredBy = ["k3s.service" "nginx.service"];
      before = ["k3s.service" "nginx.service"];
      requires = ["docker-registry.service"];
      after = ["docker-registry.service"];
      path = [pkgs.curl pkgs.fluxcd pkgs.oras pkgs.jq pkgs.openssl pkgs.gnugrep];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -euo pipefail
        export HOME=${dir}
        mkdir -p ${dir}/repo/{infra,workload}
        cd ${dir}/repo
        ${pkgs.age}/bin/age-keygen -pq -o ${key} 2>/dev/null
        recipient=$(${pkgs.age}/bin/age-keygen -y ${key})
        case "$recipient" in age1pq1*) ;; *) exit 1 ;; esac
        ${pkgs.sops}/bin/sops encrypt --age "$recipient" --encrypted-regex '^(data|stringData)$' \
          --input-type yaml --output-type yaml /dev/stdin >workload/proof.sops.yaml <<'YAML'
        apiVersion: v1
        kind: Secret
        metadata:
          name: proof
          namespace: default
          annotations:
            kustomize.toolkit.fluxcd.io/substitute: disabled
        stringData:
          value: proof
          agent.env: |
            WOODPECKER_AGENT_SECRET=${"$"}{fixture}
        YAML
        grep -q 'ENC\[AES256_GCM' workload/proof.sops.yaml
        cat >infra/publisher.yaml <<'YAML'
        apiVersion: v1
        kind: ServiceAccount
        metadata: {name: publish-proof, namespace: flux-system}
        automountServiceAccountToken: false
        ---
        apiVersion: rbac.authorization.k8s.io/v1
        kind: Role
        metadata: {name: publish-proof, namespace: default}
        rules:
          - apiGroups: [""]
            resources: [secrets]
            resourceNames: [proof]
            verbs: [get, patch, create]
        ---
        apiVersion: rbac.authorization.k8s.io/v1
        kind: RoleBinding
        metadata: {name: publish-proof, namespace: default}
        roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: publish-proof}
        subjects:
          - {kind: ServiceAccount, name: publish-proof, namespace: flux-system}
        ---
        apiVersion: kustomize.toolkit.fluxcd.io/v1
        kind: Kustomization
        metadata: {name: proof, namespace: flux-system}
        spec:
          interval: 1m
          retryInterval: 10s
          serviceAccountName: publish-proof
          prune: false
          sourceRef: {kind: OCIRepository, name: nixos}
          path: ./workload
          postBuild:
            substitute:
              fixture: changed
          decryption:
            provider: sops
            secretRef: {name: sops-age}
        YAML
        cd ..
        openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=proof \
          -addext subjectAltName=IP:${gateway} -keyout server.key -out server.crt
        chown nginx:nginx server.key
        curl -fsS --retry 10 --retry-connrefused http://127.0.0.1:5000/v2/ >/dev/null
        flux build artifact --path ./repo --output layer.tgz
        printf '{}' > config
        oras push --plain-http 127.0.0.1:5000/proof:release \
          --config config:application/vnd.cncf.flux.config.v1+json \
          layer.tgz:application/vnd.cncf.flux.content.v1.tar+gzip
        digest=$(oras resolve --plain-http 127.0.0.1:5000/proof:release)
        jq -e --rawfile ca server.crt --arg digest "$digest" '
          select($digest | test("^sha256:[0-9a-f]{64}$")) |
          {apiVersion:"v1",kind:"List",items:[
            {apiVersion:"v1",kind:"Secret",metadata:{name:"${certSecretName}",namespace:"flux-system"},stringData:{"ca.crt":$ca}},
            (.spec.ref.digest = $digest)
          ]}' ${template} >root.json
      '';
    };
  };
  testScript = ''
    import base64
    import json
    from datetime import timedelta

    machine.start()
    machine.wait_for_unit("proof-source.service")
    flux = "k3s kubectl -n flux-system "
    machine.wait_until_succeeds(
        flux + "wait --for=condition=Ready kustomization.kustomize.toolkit.fluxcd.io/proof --timeout=10s",
        timeout=timedelta(minutes=12),
    )
    def read_secret():
        return json.loads(machine.succeed("k3s kubectl -n default get secret proof -o json"))

    def reconcile(tag):
        obj = "kustomization.kustomize.toolkit.fluxcd.io/proof"
        machine.succeed(flux + f"annotate --overwrite {obj} reconcile.fluxcd.io/requestedAt={tag}")
        machine.wait_until_succeeds(
            flux + "get " + obj + " -o jsonpath='{.status.lastHandledReconcileAt}' | grep -qx " + tag,
            timeout=180,
        )
        machine.succeed(flux + "wait --for=condition=Ready " + obj + " --timeout=30s")

    # stringData must survive substitution, converge without another write,
    # and repair a change to the stored data on the same Secret.
    original = read_secret()
    assert {k: base64.b64decode(v).decode() for k, v in original["data"].items()} == {
        "value": "proof",
        "agent.env": "WOODPECKER_AGENT_SECRET=${"$"}{fixture}\n",
    }
    reconcile("repeat")
    assert read_secret()["metadata"]["resourceVersion"] == original["metadata"]["resourceVersion"]
    machine.succeed("""k3s kubectl -n default patch secret proof --type=merge -p '{"data":{"value":"d3Jvbmc="}}'""")
    reconcile("repair")
    repaired = read_secret()
    assert repaired["data"] == original["data"]
    assert repaired["metadata"]["uid"] == original["metadata"]["uid"]

    publisher = " --as=system:serviceaccount:flux-system:publish-proof"
    machine.succeed("k3s kubectl -n default auth can-i get secret/proof" + publisher)
    assert machine.fail(flux + "auth can-i get secret/sops-age" + publisher).strip().startswith("no")
    # A misplaced host identity must never replace the enrolled cluster key.
    machine.succeed(
        "mv /run/flux-test.age /run/expected.age",
        "${pkgs.age}/bin/age-keygen -pq -o /run/flux-test.age 2>/dev/null",
    )
    machine.fail("systemctl restart flux-sops-age.service")
    check_key = (
        flux + "get secret sops-age -o jsonpath='{.data.identity\\.agekey}' "
        "| base64 -d | cmp -s - "
    )
    machine.succeed(check_key + "/run/expected.age")
    machine.succeed(
        "mv /run/expected.age /run/flux-test.age",
        flux + """patch secret sops-age --type=merge -p '{"data":{"extra.agekey":"dGVzdA=="}}'""",
    )
    machine.fail("systemctl restart flux-sops-age.service")
    machine.succeed(
        flux + "get secret sops-age -o jsonpath='{.data.extra\\.agekey}' | grep -qx dGVzdA==",
        flux + "delete secret sops-age",
        flux + "create secret generic sops-age --type=example.com/wrong --from-file=identity.agekey=/run/flux-test.age",
    )
    machine.fail("systemctl restart flux-sops-age.service")
    machine.succeed(
        flux + "delete secret sops-age",
        "systemctl restart flux-sops-age.service",
        check_key + "/run/flux-test.age",
    )
    machine.succeed("k3s kubectl -n default get secret proof -o jsonpath='{.data.value}' | base64 -d | grep -qx proof")
  '';
}
