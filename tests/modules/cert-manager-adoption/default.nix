{
  pkgs,
  fresh ? false,
  inPlace ? false,
}: let
  inherit (pkgs) lib;
  chart = pkgs.mmell.lib.data.cluster.charts.cert-manager;
  pins = assert chart.version == "v1.20.2"; builtins.fromJSON (builtins.readFile ./images.json);
  images = import ./images.nix {
    inherit pkgs pins;
    inherit (chart) version;
  };
  package = pkgs.fetchurl {
    name = "charts.jetstack.io-cert-manager-${chart.version}.tgz";
    url = "${chart.repo}/cert-manager-${chart.version}.tgz";
    inherit (chart) hash;
  };
  registry = import ./registry.nix {inherit pkgs package;};
  bootstrap = ../../../kubernetes/infrastructure/erebonia;
in
  pkgs.testers.runNixOSTest {
    name =
      if fresh
      then "cert-manager-fresh"
      else if inPlace
      then "cert-manager-in-place"
      else "cert-manager-adoption";
    nodes.machine = {config, ...}: let
      phase = config.rehearsalPhase;
      legacy = phase == "legacy";
      adopting = builtins.elem phase ["adopt" "upgrade"];
      selection =
        if adopting
        then phase
        else "stage";
      template = import ../flux-pilot/legacy.nix {
        inherit pkgs;
        inherit (config.services.flux.git) source;
      };
    in {
      imports = [
        ../../lib/test-minimal-base.nix
        ../../../hosts/erebonia/k3s/flux.nix
      ];
      options.rehearsalPhase = lib.mkOption {
        type = lib.types.enum ["legacy" "stage" "adopt" "upgrade" "rescue"];
        default =
          if fresh
          then "stage"
          else "legacy";
      };
      config = {
        _module.args.self = {};
        virtualisation = {
          memorySize = 4608;
          cores = 3;
          diskSize = 12000;
          useBootLoader = true;
          fileSystems."/".autoResize = true;
          emptyDiskImages = lib.optional (!fresh) {
            size = 6144;
            driveConfig.deviceExtraOpts.serial = "restore";
          };
        };
        boot.growPartition = true;
        boot.loader.grub.enable = true;
        boot.loader.timeout = 1;
        networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
        networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
        networking.hosts."10.42.0.1" = ["test.example"];
        services.k3s = {
          enable = true;
          package = pkgs.mmell.k3s;
          images = [config.services.k3s.package.airgap-images] ++ images;
          disable = ["metrics-server" "local-storage"];
          # Frozen pre-transfer chart values from generation 97.
          autoDeployCharts.cert-manager = lib.mkIf legacy (chart
            // {
              targetNamespace = "cert-manager";
              createNamespace = true;
              values = {
                crds.enabled = true;
                replicaCount = 1;
                webhook.replicaCount = 1;
                cainjector.replicaCount = 1;
              };
            });
          manifests = {
            flux-infrastructure.enable = false;
            flux-pilot.source = ../flux-pilot/pilot.yaml;
            flux-root.source = lib.mkForce "/run/root-${selection}.json";
            stepca-clusterissuer = lib.mkIf legacy {source = "/var/lib/proof/legacy-issuer.yaml";};
            flux-platform = lib.mkIf (phase == "stage" || adopting) {source = bootstrap + "/platform.yaml";};
            flux-platform-roots = lib.mkIf adopting {source = bootstrap + "/roots.yaml";};
            coredns-custom.content = [
              {
                apiVersion = "v1";
                kind = "ConfigMap";
                metadata = {
                  name = "coredns-custom";
                  namespace = "kube-system";
                };
                data."test.server" = "test.example:53 {\n hosts {\n 10.42.0.1 test.example\n }\n}";
              }
            ];
          };
        };
        services.flux.git = {
          # Pin the fixture service across switches. The boot script inserts
          # the three actual SHAs into separate runtime manifests.
          revision = builtins.hashString "sha1" "fixture";
          url = "https://10.42.0.1:8443/proof.git";
        };
        specialisation = lib.genAttrs (["adopt"] ++ lib.optionals (!fresh) ["stage" "upgrade" "rescue"]) (name: {
          configuration.rehearsalPhase = name;
        });
        # Avoid unpacking the same pinned archives on every recovery reboot.
        systemd.tmpfiles.rules = ["f /var/lib/rancher/k3s/agent/images/.cache.json 0600 root root -"];
        systemd.services.k3s.enable = lib.mkIf (phase == "rescue") (lib.mkForce false);
        environment.systemPackages = [pkgs.kubernetes-helm pkgs.jq pkgs.yq-go pkgs.openssl pkgs.cmctl];
        environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        environment.etc = {
          "phase".text = phase;
          "guard.yaml".source = ../../../docs/operations/retire-cert-manager.yaml;
          "release.yaml".source = ../../../kubernetes/bases/cert-manager/release.yaml;
          "sentinel.yaml".source = ./sentinel.yaml;
          "pins.json".source = ./images.json;
          "roots.yaml".source = bootstrap + "/roots.yaml";
          "chart.tgz".source = package;
        };
        systemd.services.git-fixture = {
          requiredBy = ["nginx.service" "test-ca.service" "k3s.service"];
          before = ["nginx.service" "test-ca.service" "k3s.service"];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            (
              export PATH=${lib.makeBinPath [pkgs.gitMinimal pkgs.step-cli pkgs.openssl pkgs.yq-go pkgs.jq]}:$PATH
              export pilot=${../flux-pilot/workload}
              export tree=${../../../kubernetes} registry=${registry} template=${template}
              ${pkgs.bash}/bin/bash ${./fixture.sh}
            )
          '';
        };
        systemd.services.test-ca = {
          wantedBy = ["multi-user.target"];
          serviceConfig.ExecStart = "${pkgs.step-ca}/bin/step-ca /var/lib/test-ca/config/ca.json --password-file /var/lib/test-ca/password";
        };
        services.fcgiwrap.instances.git.socket = {
          user = "nginx";
          group = "nginx";
        };
        services.nginx = {
          enable = true;
          virtualHosts.proof = {
            onlySSL = true;
            listen = [
              {
                addr = "0.0.0.0";
                port = 8443;
                ssl = true;
              }
            ];
            sslCertificate = "/var/lib/proof/ca.crt";
            sslCertificateKey = "/var/lib/proof/server.key";
            locations."/".extraConfig = ''
              include ${pkgs.nginx}/conf/fastcgi_params;
              fastcgi_param SCRIPT_FILENAME ${pkgs.gitMinimal}/libexec/git-core/git-http-backend;
              fastcgi_param GIT_PROJECT_ROOT /var/lib/proof;
              fastcgi_param GIT_HTTP_EXPORT_ALL 1;
              fastcgi_param GIT_CONFIG_COUNT 1;
              fastcgi_param GIT_CONFIG_KEY_0 safe.directory;
              fastcgi_param GIT_CONFIG_VALUE_0 /var/lib/proof/proof.git;
              fastcgi_param PATH_INFO $uri;
              fastcgi_pass unix:/run/fcgiwrap-git.sock;
            '';
          };
          virtualHosts.registry = {
            listen = [
              {
                addr = "0.0.0.0";
                port = 5000;
              }
            ];
            root = registry;
            extraConfig = "if (-f /var/lib/proof/interrupt) { return 503; }";
            locations."= /v2/".extraConfig = ''return 200 "{}";'';
            locations."~ ^/v2/[^/]+/manifests/(sha256:[a-f0-9]+)$".extraConfig = ''
              default_type application/vnd.oci.image.manifest.v1+json;
              add_header Docker-Content-Digest $1;
            '';
            locations."/v2/".extraConfig = "default_type application/octet-stream;";
          };
        };
      };
    };
    testScript = builtins.replaceStrings ["@retire@" "@migrate@" "@inPlace@"] [
      "${../../../scripts/lib/retire-helmchart.sh}"
      "${../../../scripts/lib/migrate-cert-manager.sh}"
      (lib.optionalString inPlace "1")
    ] (builtins.readFile ./test.py);
  }
