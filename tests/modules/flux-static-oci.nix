{pkgs}: let
  registry = "localhost:5000";
  infra = "./hosts/erebonia/kubernetes/infrastructure";
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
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
      # The shared Docker archive has a temporary tag. The workload uses
      # the same registry name as the host's Woodpecker consumers.
      substitute template deployment.yaml --replace-fail '@IMAGE@' "${registry}/proof@$digest"
      unlink template
      grep -F "${registry}/proof@$digest" deployment.yaml
    '';
    bundle = import ../../lib/common/cluster/static-oci/bundle.nix {
      inherit pkgs tree;
      # Simulate different image bytes for the same source revision.
      revision = builtins.hashString "sha1" "fixture";
    };
  in {inherit image bundle;};
in
  pkgs.testers.runNixOSTest {
    name = "flux-static-oci";
    nodes.machine = {config, ...}: let
      version =
        if config.specialisation == {}
        then "b"
        else "a";
      inherit (release version) image bundle;
    in {
      imports = [
        ../lib/test-minimal-base.nix
        bootstrapModule
        (import ../../hosts/erebonia/k3s/registry.nix {
          inherit pkgs bundle;
          repositories.proof = image;
        })
      ];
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
      };
      environment.systemPackages = [pkgs.jq];
      environment.etc = {
        "proof/index.json".source = "${image}/index.json";
        "proof/bundle.json".source = "${bundle}/index.json";
      };
      services.nginx.virtualHosts = pkgs.lib.genAttrs ["local-images" "flux-source"] (_: {
        extraConfig = "access_log /var/log/nginx/registry.log;";
      });
    };
    testScript = builtins.readFile ./flux-static-oci.py;
  }
