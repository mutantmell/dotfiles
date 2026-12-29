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
          apiVersion: kustomize.toolkit.fluxcd.io/v1
          kind: Kustomization
          metadata: {name: proof, namespace: flux-system}
          spec:
            interval: 1m
            retryInterval: 10s
            prune: true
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
        flux + "delete secret sops-age",
        "systemctl restart flux-sops-age.service",
        check_key + "/run/flux-test.age",
    )
    machine.succeed("k3s kubectl -n default get secret proof -o jsonpath='{.data.value}' | base64 -d | grep -qx proof")
  '';
}
