{pkgs}: let
  registry = "10.42.0.1:5000";
  infra = "./hosts/erebonia/kubernetes/infrastructure";
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
  root = import ../../modules/flux/kubernetes/infrastructure.nix {infrastructurePath = infra;};
  release = version: let
    fixture = import ./flux-proof.nix {inherit pkgs version;};
    image = import ../../lib/common/cluster/static-oci/image.nix {
      inherit pkgs;
      archive = fixture.image;
      sourceTag = "${fixture.name}:${version}";
    };
    tree = pkgs.runCommand "proof-tree" {nativeBuildInputs = [pkgs.kustomize pkgs.jq];} ''
      mkdir -p "$out/${infra}" "$out/hosts/erebonia/kubernetes/workloads/pilot"
      cd "$out/${infra}"
      cp ${./flux-pilot}/pilot.yaml .
      sed 's/kind: GitRepository/kind: OCIRepository/' ${./flux-pilot}/pilot-root.yaml >pilot-root.yaml
      kustomize create --autodetect
      kustomize build >/dev/null
      cd ../workloads/pilot
      ${fixture.writeTemplate}
      digest=$(jq -er '.manifests | select(length == 1) | .[0].digest' ${image}/index.json)
      IMAGE="${fixture.name}@$digest" bash ${./flux-render.sh} template |
        sed 's/127.0.0.1:5000/${registry}/' >deployment.yaml
      unlink template
      grep -F "${registry}/proof@$digest" deployment.yaml
    '';
    bundle = import ../../lib/common/cluster/static-oci/bundle.nix {
      inherit pkgs tree;
      # Simulate different image bytes for the same source revision.
      revision = builtins.hashString "sha1" "fixture";
    };
    routes = import ../../lib/common/cluster/static-oci {
      inherit pkgs;
      repositories = {
        proof = image;
        "clusters/test.v1" = bundle;
      };
    };
  in {inherit image bundle routes;};
in
  pkgs.testers.runNixOSTest {
    name = "flux-static-oci";
    nodes.machine = {config, ...}: let
      version =
        if config.specialisation == {}
        then "b"
        else "a";
      inherit (release version) routes image bundle;
      source = "/run/test-oci/source-${version}.json";
    in {
      imports = [../lib/test-minimal-base.nix bootstrapModule];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 10240;
        useBootLoader = true;
        fileSystems."/".autoResize = true;
      };
      boot.growPartition = true;
      boot.loader.grub.enable = true;
      boot.loader.timeout = 1;
      specialisation.b.configuration = {};
      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        images = [config.services.k3s.package.airgap-images] ++ archives;
        disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
        manifests = {
          flux-root.source = source;
          flux-infrastructure.content =
            root
            // {
              spec =
                root.spec
                // {
                  sourceRef = {
                    kind = "OCIRepository";
                    name = "nixos";
                  };
                };
            };
        };
      };
      environment.systemPackages = [pkgs.jq];
      environment.etc = {
        "rancher/k3s/registries.yaml".text = ''
          configs:
            "${registry}":
              tls:
                ca_file: /run/test-oci/ca.crt
        '';
        "proof/index.json".source = "${image}/index.json";
        "proof/bundle.json".source = "${bundle}/index.json";
      };
      system.activationScripts.testOCI.deps = ["users"];
      system.activationScripts.testOCI.text = ''
        set -e
        mkdir -p /run/test-oci
        if [ ! -e /run/test-oci/ca.crt ]; then
          ${pkgs.openssl}/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
            -keyout /run/test-oci/server.key -out /run/test-oci/ca.crt \
            -subj /CN=proof -addext subjectAltName=IP:10.42.0.1
          chown nginx:nginx /run/test-oci/server.key
        fi
        ${pkgs.jq}/bin/jq --rawfile ca /run/test-oci/ca.crt '
          {apiVersion:"v1",kind:"List",items:[
            {apiVersion:"v1",kind:"Secret",metadata:{name:"test-ca",namespace:"flux-system"},stringData:{"ca.crt":$ca}},
            {apiVersion:"source.toolkit.fluxcd.io/v1",kind:"OCIRepository",
             metadata:{name:"nixos",namespace:"flux-system"},
             spec:{interval:"30s",url:"oci://${registry}/clusters/test.v1",ref:{digest:.manifests[0].digest},certSecretRef:{name:"test-ca"}}}
          ]}' ${bundle}/index.json >${source}.tmp
        mv ${source}.tmp ${source}
      '';
      services.nginx = {
        enable = true;
        virtualHosts.proof = pkgs.lib.mkMerge [
          routes
          {
            onlySSL = true;
            listen = [
              {
                addr = "0.0.0.0";
                port = 5000;
                ssl = true;
              }
            ];
            sslCertificate = "/run/test-oci/ca.crt";
            sslCertificateKey = "/run/test-oci/server.key";
            extraConfig = "access_log /var/log/nginx/registry.log;";
          }
        ];
      };
    };
    testScript = builtins.readFile ./flux-static-oci.py;
  }
