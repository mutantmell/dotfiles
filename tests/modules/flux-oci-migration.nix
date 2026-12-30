# Reproduce the retired Git publisher only in this isolated VM. The same
# k3s datastore and Flux roots must survive activation in both directions.
{pkgs}: let
  inherit (pkgs) lib;
  inherit (import ../../hosts/erebonia/k3s/registry-endpoints.nix) gateway;
  infrastructurePath = "./hosts/erebonia/kubernetes/infrastructure";
  root = import ../../modules/flux/kubernetes/infrastructure.nix {inherit infrastructurePath;};
  gitRoot = lib.recursiveUpdate root {spec.sourceRef.kind = "GitRepository";};
  substitute = name: {
    substituteFrom = [
      {
        kind = "ConfigMap";
        inherit name;
      }
    ];
  };
  treeFor = git: let
    base =
      if git
      then gitRoot
      else root;
    ci = lib.recursiveUpdate base {
      metadata.name = "ci-workloads";
      spec = {path = "${infrastructurePath}/ci";} // lib.optionalAttrs git {postBuild = substitute "ci-selection";};
    };
    child = lib.recursiveUpdate base {
      metadata.name = "pilot";
      spec =
        {path = "./hosts/erebonia/kubernetes/workloads/pilot";}
        // lib.optionalAttrs git {
          sourceRef.name = "\${ciSource}";
          postBuild = substitute "\${ciSource}";
        };
    };
    marker = {
      apiVersion = "v1";
      kind = "ConfigMap";
      metadata = {
        name = "proof";
        namespace = "flux-system";
      };
      data.origin =
        if git
        then "\${origin}"
        else "oci";
    };
  in
    pkgs.runCommand "migration-tree" {} ''
      mkdir -p "$out/${infrastructurePath}/ci" "$out/hosts/erebonia/kubernetes/workloads/pilot"
      cd "$out/${infrastructurePath}"
      printf "%s\n" "apiVersion: kustomize.config.k8s.io/v1beta1" "kind: Kustomization" "resources: [ci.yaml]" > kustomization.yaml
      echo '${builtins.toJSON ci}' > ci.yaml
      ${lib.optionalString (!git) ''
        echo '---' >> ci.yaml
        cat ${../../hosts/erebonia/kubernetes/infrastructure/runtimeclasses.yaml} >> ci.yaml
        cp -r ${../../hosts/erebonia/kubernetes/workloads/runtimeclasses} ../workloads/runtimeclasses
      ''}
      echo '${builtins.toJSON child}' > ci/pilot.yaml
      echo '${builtins.toJSON marker}' > ../workloads/pilot/proof.yaml
    '';
  remote = pkgs.runCommand "migration-git" {nativeBuildInputs = [pkgs.gitMinimal];} ''
    export HOME="$TMPDIR" GIT_AUTHOR_DATE="2000-01-01T00:00:00Z" GIT_COMMITTER_DATE="2000-01-01T00:00:00Z"
    git init -b main
    cp -r ${treeFor true}/. .
    git add .
    git -c user.name=fixture -c user.email=test@example.com commit -m fixture
    git clone --bare . "$out/proof.git"
    git rev-parse HEAD > "$out/revision"
  '';
  gitSource = pkgs.runCommand "git-source.json" {} ''
    ${pkgs.jq}/bin/jq -n --arg commit "$(cat ${remote}/revision)" '{
      apiVersion:"source.toolkit.fluxcd.io/v1",kind:"GitRepository",
      metadata:{name:"nixos",namespace:"flux-system"},
      spec:{url:"http://${gateway}:8080/proof.git",interval:"1m",ref:{commit:$commit}}
    }' > "$out"
  '';
  inputs = pkgs.runCommand "ci-inputs.json" {} ''
    ${pkgs.jq}/bin/jq '
      ("ci-" + .spec.ref.commit) as $name |
      {apiVersion:"v1",kind:"List",items:[
        {apiVersion:"v1",kind:"ConfigMap",immutable:true,
         metadata:{name:$name,namespace:"flux-system"},data:{origin:"git"}},
        (.metadata.name=$name),
        {apiVersion:"v1",kind:"ConfigMap",
         metadata:{name:"ci-selection",namespace:"flux-system",
                   labels:{"reconcile.fluxcd.io/watch":"Enabled"}},
         data:{ciSource:$name}}
      ]}' ${gitSource} > "$out"
  '';
  bundle = import ../../lib/common/cluster/static-oci/bundle.nix {
    inherit pkgs;
    tree = treeFor false;
  };
in
  pkgs.testers.runNixOSTest {
    name = "flux-oci-migration";
    nodes.machine = {config, ...}: {
      imports = [../lib/test-minimal-base.nix ./flux-standalone.nix];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 6144;
      };
      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      environment.systemPackages = [pkgs.jq];
      environment.etc = {
        "proof/revision".source = "${remote}/revision";
        "proof/index.json".source = "${bundle}/index.json";
        "proof/retire.sh".source = ../../hosts/erebonia/k3s/retire-manifests.sh;
      };
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        images = [config.services.k3s.package.airgap-images];
        disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
        manifests = {
          runtimeclasses = lib.mkIf (!config.services.flux.oci.enable) {
            content = [
              {
                apiVersion = "node.k8s.io/v1";
                kind = "RuntimeClass";
                metadata.name = "runsc";
                handler = "runsc";
              }
            ];
          };
          flux-root.source = lib.mkDefault gitSource;
          flux-infrastructure.source = lib.mkDefault (pkgs.writeText "git-root.json" (builtins.toJSON gitRoot));
        };
      };
      systemd.services.woodpecker-ci-import-images = lib.mkIf (!config.services.flux.oci.enable) {
        wantedBy = ["multi-user.target"];
        after = ["k3s.service"];
        serviceConfig.Type = "oneshot";
        script = ''
          ln -sfn ${inputs} /var/lib/rancher/k3s/server/manifests/flux-ci-inputs.yaml
        '';
      };
      services.fcgiwrap.instances.git.socket = {
        user = "nginx";
        group = "nginx";
      };
      services.nginx = {
        enable = true;
        virtualHosts.git = {
          listen = [
            {
              addr = "0.0.0.0";
              port = 8080;
            }
          ];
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
      specialisation.oci.configuration.imports = [
        (import ../../hosts/erebonia/k3s/registry.nix {
          inherit pkgs bundle;
          repositories = {};
        })
      ];
    };
    testScript = builtins.readFile ./flux-oci-migration.py;
  }
