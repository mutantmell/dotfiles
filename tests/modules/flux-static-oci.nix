{pkgs}: let
  registry = "localhost:5000";
  infra = "./hosts/erebonia/kubernetes/infrastructure";
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
  infrastructure = ../../hosts/erebonia/kubernetes/infrastructure;
  workloads = ../../hosts/erebonia/kubernetes/workloads;
  # Use the Multus chart contract but only install a disposable ConfigMap.
  # The VM needs no secondary network and never runs an additional CNI.
  chartRepo = pkgs.runCommand "retirement-chart" {nativeBuildInputs = [pkgs.kubernetes-helm pkgs.yq-go];} ''
    mkdir -p "$out" proof/templates
    yq '{"apiVersion": "v2", "name": .spec.chart, "version": .spec.version}' ${workloads}/multus-chart/chart.yaml > proof/Chart.yaml
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: uninstall-proof}\n' > proof/templates/proof.yaml
    helm package proof -d "$out"
    helm repo index "$out"
  '';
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
      cp ${infrastructure}/{publisher-bindings,retirement}.yaml .
      # Keep sources and platform isolation independent of the release.
      yq 'select(.metadata.name == "publish-network" or .metadata.name == "multus-chart" or .metadata.name == "scope-virtualization")' ${infrastructure}/virtualization.yaml > network.yaml
      mkdir -p ../workloads/multus-chart
      cp ${workloads}/multus-chart/*.yaml ../workloads/multus-chart/
      chmod u+w ../workloads/multus-chart/repository.yaml
      yq -i '.spec.url = "http://10.42.0.1:8080/charts"' ../workloads/multus-chart/repository.yaml
      yq 'select(.kind == "ValidatingAdmissionPolicy" or .kind == "ValidatingAdmissionPolicyBinding")' ${infrastructure}/platform.yaml > policies.yaml
      # A→B retires one publisher and one release with all their grants.
      # A→C skips B entirely and also retires the remaining RuntimeClasses.
      runtimeclasses() {
        local child=$1
        local manifest=${infrastructure}/runtimeclasses.yaml
        if [[ $child == retired ]]; then
          sed -e 's/publish-runtimeclasses/publish-retired/g' \
              -e 's/name: runtimeclasses/name: retired/' \
              -e 's|workloads/runtimeclasses|workloads/retired|' \
              -e 's/runsc, runc-kvm/retired/' "$manifest" > retired.yaml
        else
          # Reuse the KubeVirt publisher name to exercise the real health-only
          # grant alongside two consumers of one cleanup role.
          sed 's/publish-runtimeclasses/publish-kubevirt/g; s/runsc, runc-kvm/runsc, runc-kvm, shared/' "$manifest" > runtimeclasses.yaml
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
          yq 'select(.kind != "ValidatingAdmissionPolicy" and .kind != "ValidatingAdmissionPolicyBinding")' ${infrastructure}/platform.yaml > platform.yaml
          # An unrelated disposable policy must still be garbage collected.
          yq 'select(.metadata.name == "isolate-platform") | del(.metadata.annotations)' policies.yaml |
            sed 's/isolate-platform/temporary/g; s/flux-platform/unused-proof/g' > temporary.yaml
          yq 'select(.metadata.name == "multus")' ${infrastructure}/network-roots.yaml > multus-root.yaml
          mkdir -p ../workloads/multus
          cp ${workloads}/multus/kustomization.yaml ../workloads/multus/
          yq 'del(.spec.values)' ${workloads}/multus/release.yaml > ../workloads/multus/release.yaml
          runtimeclasses runtimeclasses both
          runtimeclasses retired retired
          yq 'select(.kind == "Role" or .kind == "RoleBinding") | .metadata.namespace = "flux-system"' ${infrastructure}/compute-roots.yaml > health.yaml
          yq 'select(.kind == "Kustomization") | .metadata.name = "shared" | .spec.path = "./hosts/erebonia/kubernetes/workloads/shared"' runtimeclasses.yaml > shared.yaml
          mkdir -p ../workloads/shared
          cp ../workloads/runtimeclasses/kustomization.yaml ../workloads/shared/
          yq 'select(.metadata.name == "runsc") | .metadata.name = "shared"' ../workloads/runtimeclasses/classes.yaml > ../workloads/shared/classes.yaml
          ;;
        b)
          runtimeclasses runtimeclasses runsc
          ;;
        c)
          # Withdraw chart approval and the release together. The real Helm
          # controller must still finish deleting the previously approved spec.
          chart=$(yq '.spec.chartRef.name' ${workloads}/multus/release.yaml)
          sed -i "s/object.spec.chartRef.name == '$chart'/false/" policies.yaml
          grep -q '^[[:space:]]*false$' policies.yaml
          ;;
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
      services.nginx.virtualHosts =
        {
          charts = {
            listen = [
              {
                addr = "0.0.0.0";
                port = 8080;
              }
            ];
            locations."/charts/".alias = "${chartRepo}/";
          };
        }
        // pkgs.lib.genAttrs ["local-images" "flux-source"] (_: {
          extraConfig = "access_log /var/log/nginx/registry.log;";
        });
    };
    testScript = builtins.readFile ./flux-static-oci.py;
  }
