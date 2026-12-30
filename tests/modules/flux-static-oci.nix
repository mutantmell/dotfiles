{pkgs}: let
  registry = "localhost:5000";
  infra = "./hosts/erebonia/kubernetes/infrastructure";
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
  infrastructure = ../../hosts/erebonia/kubernetes/infrastructure;
  release = generation: let
    version =
      if generation == "a"
      then "a"
      else "b";
    fixture = import ./flux-proof.nix {inherit pkgs version;};
    image = import ../../lib/common/cluster/static-oci/image.nix {
      inherit pkgs registry;
      repository = "proof";
      archive = fixture.image;
      sourceTag = "${fixture.name}:${version}";
    };
    tree = pkgs.runCommand "proof-tree" {nativeBuildInputs = [pkgs.kustomize pkgs.yq-go];} ''
      mkdir -p "$out/${infra}" "$out/hosts/erebonia/kubernetes/workloads/pilot"
      cd "$out/${infra}"
      cp ${./flux-pilot}/{pilot,pilot-root}.yaml .
      cp ${infrastructure}/publisher-bindings.yaml .
      # Two independent retirement sequences use the real scoped publisher.
      # A→B removes a whole child and an item from the surviving inventory.
      # B→C withdraws the former child's grants and retires the second child.
      runtimeclasses() {
        local child=$1
        local manifest=${infrastructure}/runtimeclasses.yaml
        if [[ $child == retired ]]; then
          sed -e 's/publish-runtimeclasses/publish-retired/g' \
              -e 's/name: runtimeclasses/name: retired/' \
              -e 's|workloads/runtimeclasses|workloads/retired|' \
              -e 's/runsc, runc-kvm/retired/' "$manifest" > retired.yaml
        else
          cat "$manifest" > runtimeclasses.yaml
        fi
        if [[ $2 == grants ]]; then
          yq -i 'select(.kind != "Kustomization")' "$child.yaml"
          return
        fi
        mkdir -p "../workloads/$child"
        cp ${../../hosts/erebonia/kubernetes/workloads/runtimeclasses}/kustomization.yaml "../workloads/$child/"
        local classes=${../../hosts/erebonia/kubernetes/workloads/runtimeclasses}/classes.yaml
        case $2 in
          both) cat "$classes";;
          runsc) yq 'select(.metadata.name == "runsc")' "$classes";;
          retired) yq 'select(.metadata.name == "runsc") | .metadata.name = "retired"' "$classes";;
        esac > "../workloads/$child/classes.yaml"
      }
      case ${generation} in
        a)
          cp ${infrastructure}/platform.yaml .
          runtimeclasses runtimeclasses both
          runtimeclasses retired retired
          ;;
        b)
          runtimeclasses runtimeclasses runsc
          runtimeclasses retired grants
          ;;
        c) runtimeclasses runtimeclasses grants;;
      esac
      kustomize create --autodetect
      # Exercise production namespace retention even when platform.yaml goes away.
      yq -i '.patches = load("${infrastructure}/kustomization.yaml").patches' kustomization.yaml
      kustomize build >/dev/null
      cd ../workloads/pilot
      ${fixture.writeTemplate}
      substitute template deployment.yaml --replace-fail '@IMAGE@' "$(cat ${image.reference})"
      unlink template
      grep -Ff ${image.reference} deployment.yaml
    '';
    bundle = import ../../lib/common/cluster/static-oci/bundle.nix {
      inherit pkgs tree;
    };
  in {inherit image bundle;};
in
  pkgs.testers.runNixOSTest {
    name = "flux-static-oci";
    nodes.machine = {config, ...}: let
      generation =
        if config.specialisation != {}
        then "a"
        else if builtins.elem "retire" config.system.nixos.tags
        then "c"
        else "b";
      inherit (release generation) image bundle;
    in {
      imports = [
        ../lib/test-minimal-base.nix
        bootstrapModule
        (import ../../hosts/erebonia/k3s/registry.nix {
          inherit pkgs bundle;
          repositories.${image.repository} = image.layout;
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
      specialisation.c.configuration.system.nixos.tags = ["retire"];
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
        "proof/index.json".source = "${image.layout}/index.json";
        "proof/bundle.json".source = "${bundle}/index.json";
      };
      services.nginx.virtualHosts = pkgs.lib.genAttrs ["local-images" "flux-source"] (_: {
        extraConfig = "access_log /var/log/nginx/registry.log;";
      });
    };
    testScript = builtins.readFile ./flux-static-oci.py;
  }
