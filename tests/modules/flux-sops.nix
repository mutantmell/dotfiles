# Exercise the deployed controller with a PQ identity created only in the VM.
{pkgs}:
pkgs.testers.runNixOSTest {
  name = "flux-sops";
  nodes.machine = {
    config,
    lib,
    ...
  }: let
    remote = "/run/remote";
    key = "/run/flux-test.age";
    git = "${pkgs.gitMinimal}/bin/git";
    fixture = import ./flux-git-server.nix {
      inherit pkgs remote;
      chartRepo = remote;
      template = config.services.flux.git.source;
    };
  in {
    imports = [../lib/test-minimal-base.nix ../../hosts/erebonia/k3s/flux.nix];
    config = lib.mkMerge [
      fixture
      {
        _module.args.self = {};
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
          manifests.flux-root.source = lib.mkForce "/run/proof/root.json";
        };
        services.flux = {
          sops.ageKeyFile = key;
          sops.ageRecipientFile = "/run/flux-test.pub";
          git = {
            revision = builtins.hashString "sha1" "fixture";
            url = "https://10.42.0.1/proof.git";
            infrastructurePath = lib.mkForce "./infra";
          };
        };
        # The HTTPS fixture binds its source to this generated commit before k3s starts.
        system.activationScripts.gitFixture.text = lib.mkBefore (toString (pkgs.writeShellScript "create-remote" ''
          set -eu
          mkdir -p ${remote}/repo/{infra,workload}
          cd ${remote}/repo
          ${pkgs.age}/bin/age-keygen -pq -o ${key} 2>/dev/null
          recipient=$(${pkgs.age}/bin/age-keygen -y ${key})
          echo "$recipient" >/run/flux-test.pub
          case "$recipient" in age1pq1*) ;; *) exit 1 ;; esac
          ${pkgs.sops}/bin/sops encrypt --age "$recipient" --encrypted-regex '^(data|stringData)$' \
            --input-type yaml --output-type yaml /dev/stdin >workload/proof.sops.yaml <<'YAML'
          apiVersion: v1
          kind: Secret
          metadata: {name: proof, namespace: default}
          data: {value: cHJvb2Y=}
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
            sourceRef: {kind: GitRepository, name: nixos}
            path: ./workload
            decryption:
              provider: sops
              secretRef: {name: sops-age}
          YAML
          ${git} init -b main
          ${git} add infra workload
          ${git} -c user.name=Test -c user.email=test@example.org commit -m proof
          ${git} rev-parse HEAD >../revision
          mv .git ../proof.git
        ''));
      }
    ];
  };
  testScript = ''
    from datetime import timedelta

    machine.start()
    flux = "k3s kubectl -n flux-system "
    machine.wait_until_succeeds(
        flux + "wait --for=condition=Ready kustomization.kustomize.toolkit.fluxcd.io/proof --timeout=10s",
        timeout=timedelta(minutes=12),
    )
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
