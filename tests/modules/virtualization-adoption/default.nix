{
  pkgs,
  networkOnly ? false,
}: let
  inherit (pkgs) lib;
  legacy = builtins.fromJSON (builtins.readFile ./legacy.json);
  images = import ./images.nix {inherit pkgs networkOnly;};
  tree = ../../../kubernetes;
  bootstrap = tree + "/bootstrap/erebonia";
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
    # The unrelated pilot uses k3s' bundled pause image without Internet access.
    yq -i '.spec.template.spec.containers[0].image = "docker.io/rancher/mirrored-pause@sha256:f548e0e8e3dc1896ca956272154dde3314e8cc4fde0a57577ee9fa1c63f5baf4"' kubernetes/clusters/erebonia/pilot.yaml
    # Mirror Rancher on the same isolated HTTPS endpoint as the fixture Git server.
    yq -i '.spec.url = "https://10.42.0.1/charts" | .spec.certSecretRef.name = "nixos-git-ca"' kubernetes/clusters/erebonia/multus-chart/repository.yaml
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
      else "virtualization-adoption";
    nodes.machine = {config, ...}: let
      adopted = config.virtualizationAdopted;
      template = import ../../../hosts/erebonia/k3s/flux-root.nix {
        inherit pkgs;
        inherit (config.services.flux.git) source;
      };
    in {
      imports = [../../lib/test-minimal-base.nix ../../../hosts/erebonia/k3s/flux.nix];
      options.virtualizationAdopted = lib.mkEnableOption "native virtualization roots";
      config = {
        _module.args.self = {};
        specialisation.adopt.configuration.virtualizationAdopted = true;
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
              flux-root.source = lib.mkForce "/run/proof/root.json";
              flux-platform.source = bootstrap + "/platform.yaml";
              flux-virtualization = lib.mkIf adopted {source = bootstrap + "/virtualization.yaml";};
              flux-network-roots = lib.mkIf adopted {source = bootstrap + "/network-roots.yaml";};
              flux-compute-roots = lib.mkIf adopted {source = bootstrap + "/compute-roots.yaml";};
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
        system.activationScripts.gitFixture.deps = ["users"];
        system.activationScripts.gitFixture.text = ''
          mkdir -p /run/proof
          if [ ! -e /run/proof/server.crt ]; then
            ${pkgs.openssl}/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
              -keyout /run/proof/server.key -out /run/proof/server.crt -subj /CN=proof -addext subjectAltName=IP:10.42.0.1
            chown nginx:nginx /run/proof/server.key
          fi
          ${pkgs.jq}/bin/jq --rawfile ca /run/proof/server.crt --arg rev "$(cat ${remote}/revision)" '
            (.items[] | select(.kind == "Secret").stringData."ca.crt") = $ca |
            (.items[] | select(.kind == "GitRepository").spec.ref.commit) = $rev
          ' ${template} >/run/proof/root.json
        '';
        services.fcgiwrap.instances.git.socket = {
          user = "nginx";
          group = "nginx";
        };
        services.nginx = {
          enable = true;
          virtualHosts.proof = {
            onlySSL = true;
            sslCertificate = "/run/proof/server.crt";
            sslCertificateKey = "/run/proof/server.key";
            locations."/charts/".alias = "${chartRepo}/";
            locations."/".extraConfig = ''
              include ${pkgs.nginx}/conf/fastcgi_params;
              fastcgi_param SCRIPT_FILENAME ${pkgs.gitMinimal}/libexec/git-core/git-http-backend;
              fastcgi_param GIT_PROJECT_ROOT ${remote};
              fastcgi_param GIT_HTTP_EXPORT_ALL 1;
              fastcgi_param GIT_CONFIG_COUNT 1;
              fastcgi_param GIT_CONFIG_KEY_0 safe.directory;
              fastcgi_param GIT_CONFIG_VALUE_0 ${remote}/proof.git;
              fastcgi_param PATH_INFO $uri;
              fastcgi_pass unix:/run/fcgiwrap-git.sock;
            '';
          };
        };
      };
    };
    testScript =
      "network_only = ${
        if networkOnly
        then "True"
        else "False"
      }\n"
      + builtins.readFile ./test.py;
  }
