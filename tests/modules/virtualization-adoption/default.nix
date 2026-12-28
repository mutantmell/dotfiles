{
  pkgs,
  networkOnly ? false,
  workerOnly ? false,
}: let
  inherit (pkgs) lib;
  legacy = builtins.fromJSON (builtins.readFile ./legacy.json);
  images = import ./images.nix {inherit pkgs networkOnly;};
  tree = ../../../kubernetes;
  bootstrap = tree + "/infrastructure/erebonia";
  chart = import ./multus-chart.nix {inherit pkgs;};
  chartRepo = pkgs.runCommand "multus-helm-repository" {nativeBuildInputs = [pkgs.kubernetes-helm];} ''
    mkdir -p "$out"
    cp ${chart} "$out/rke2-multus-v4.2.411.tgz"
    helm repo index "$out"
  '';
  remote = pkgs.runCommand "virtualization-fixture" {nativeBuildInputs = [pkgs.gitMinimal pkgs.yq-go];} ''
    export HOME=$TMPDIR
    git init -b main
    git config http.receivepack false
    git config user.name Test
    git config user.email test@example.org
    cp -r ${tree} kubernetes
    chmod -R u+w kubernetes
    # Mirror Rancher on the same isolated HTTPS endpoint as the fixture Git server.
    yq -i '.spec.url = "https://10.42.0.1/charts" | .spec.certSecretRef.name = "nixos-git-ca"' kubernetes/clusters/erebonia/multus-chart/repository.yaml
    # Use a smaller guest in the same Flux VM declaration for the worker transfer.
    yq -i '.spec.template.spec.domain.cpu.cores = 1 |
      .spec.template.spec.domain.resources.requests.memory = "256Mi" |
      .spec.template.spec.volumes[1].emptyDisk.capacity = "256Mi"' \
      kubernetes/clusters/erebonia/woodpecker-worker/worker.yaml
    # This guest uses the real infrastructure entry point, limited to
    # networking, KubeVirt and the worker. CI admission runs separately.
    infra=kubernetes/infrastructure/erebonia
    yq -i '.resources = ["platform.yaml", "virtualization.yaml", "network-roots.yaml", "compute-roots.yaml", "ci-workloads.yaml", "publisher-bindings.yaml"]' "$infra/kustomization.yaml"
    yq -i '.resources = ["woodpecker-worker-root.yaml"] | del(.patches)' "$infra/ci/kustomization.yaml"
    yq -i '(select(.kind=="Kustomization") | .spec.dependsOn) = [{"name":"ci-workloads"},{"name":"kubevirt"}]' "$infra/ci/woodpecker-worker-root.yaml"
    git add kubernetes
    git commit -m fixture
    mkdir "$out"
    git rev-parse HEAD >"$out/revision"
    mv .git "$out/proof.git"
  '';
in
  pkgs.testers.runNixOSTest {
    name =
      if networkOnly
      then "virtualization-network-adoption"
      else if workerOnly
      then "woodpecker-worker-adoption"
      else "virtualization-adoption";
    nodes.machine = {config, ...}: let
      adopted = config.virtualizationAdopted;
      infrastructure = config.infrastructureAdopted;
      template = config.services.flux.git.source;
    in {
      imports = [../../lib/test-minimal-base.nix ../../../hosts/erebonia/k3s/flux.nix];
      options.infrastructureAdopted = lib.mkEnableOption "Git infrastructure";
      options.virtualizationAdopted = lib.mkEnableOption "native virtualization roots";
      config = lib.mkMerge [
        (import ../flux-git-server.nix {inherit pkgs remote chartRepo template;})
        {
          _module.args.self = {};
          specialisation.adopt.configuration.virtualizationAdopted = true;
          specialisation.infrastructure = lib.mkIf workerOnly {
            configuration = {
              virtualizationAdopted = true;
              infrastructureAdopted = true;
            };
          };
          virtualisation = {
            memorySize = 5504;
            cores = 4;
            diskSize = 14336;
            qemu.options = ["-cpu host"];
            useBootLoader = !networkOnly;
            fileSystems."/".autoResize = !networkOnly;
          };
          boot.growPartition = !networkOnly;
          boot.loader.grub.enable = !networkOnly;
          boot.loader.timeout = 1;
          boot.kernelModules = ["macvtap" "vhost_net" "tun"];
          boot.extraModprobeConfig = "options kvm_intel nested=1";
          networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
          networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*" "uplink.51" "vlan51*"];
          services.k3s = {
            enable = true;
            package = pkgs.mmell.k3s;
            images = [config.services.k3s.package.airgap-images] ++ images;
            disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
            autoDeployCharts.multus = lib.mkIf (!adopted) (legacy.multus
              // {
                name = "rke2-multus";
                repo = "https://rke2-charts.rancher.io";
                version = "4.2.411";
                hash = "sha256-+Z98LpMLl4IHAuzkv1VBhWPC+raxtC9UlOiJTYHZEgI=";
              });
            manifests =
              {
                flux-infrastructure.enable = infrastructure;
                flux-root.source = lib.mkForce "/run/proof/root.json";
                flux-platform = lib.mkIf (!infrastructure) {source = bootstrap + "/platform.yaml";};
                flux-virtualization = lib.mkIf (adopted && !infrastructure) {source = bootstrap + "/virtualization.yaml";};
                flux-network-roots = lib.mkIf (adopted && !infrastructure) {source = bootstrap + "/network-roots.yaml";};
                flux-compute-roots = lib.mkIf (adopted && !infrastructure) {source = bootstrap + "/compute-roots.yaml";};
                kubevirt-operator = lib.mkIf (!adopted) {source = tree + "/bases/kubevirt-operator/kubevirt-operator.yaml";};
              }
              // lib.mapAttrs (_: content: lib.mkIf (!adopted) {inherit content;}) (removeAttrs legacy ["multus"]);
          };
          services.flux.git = {
            revision = builtins.hashString "sha1" "fixture";
            url = "https://10.42.0.1/proof.git";
          };
          systemd.tmpfiles.rules = ["f /var/lib/rancher/k3s/agent/images/.cache.json 0600 root root -"];
          environment.systemPackages = [pkgs.kubernetes-helm pkgs.jq pkgs.yq-go pkgs.iproute2];
          environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
          environment.etc = {
            "handoff/kubernetes".source = tree;
            "handoff/scripts/lib".source = ../../../scripts/lib;
            "handoff/docs/operations/retire-multus.yaml".source = ../../../docs/operations/retire-multus.yaml;
            "guest.yaml".source = ./guest.yaml;
          };
          # The guest faces a peer network namespace, independent of the pod
          # network and driver console. Exercise real macvtap and guest DHCP.
          systemd.services.guest-peer = {
            requiredBy = ["k3s.service"];
            before = ["k3s.service"];
            path = [pkgs.iproute2];
            preStart = ''
              ip netns add peer
              ip link add uplink.51 type veth peer name nic netns peer
              ip link set uplink.51 up
              ip -n peer link set lo up
              ip -n peer link set nic up
              ip -n peer addr add 192.0.2.1/24 dev nic
            '';
            serviceConfig.ExecStart = "${pkgs.iproute2}/bin/ip netns exec peer ${pkgs.dnsmasq}/bin/dnsmasq -k --port=0 --dhcp-range=192.0.2.10,192.0.2.10,255.255.255.0,1h --dhcp-leasefile=/run/peer.leases --user=root";
          };
        }
      ];
    };
    testScript =
      "network_only = ${
        if networkOnly
        then "True"
        else "False"
      }\n"
      + "worker_only = ${
        if workerOnly
        then "True"
        else "False"
      }\n"
      + builtins.readFile ./test.py;
  }
