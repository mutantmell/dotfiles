{pkgs}: let
  inherit (pkgs) lib;
  image = version: import ./flux-selection.nix {inherit pkgs version;};
  wrong = "127.0.0.1:5000/proof@sha256:" + lib.concatStrings (lib.replicate 64 "0");
  # Expose main at three points in its history using immutable snapshots.
  remote = pkgs.runCommand "flux-proof-git" {nativeBuildInputs = [pkgs.gitMinimal];} ''
    export HOME=$TMPDIR GIT_AUTHOR_DATE='2001-01-01T00:00:00Z'
    export GIT_COMMITTER_DATE=$GIT_AUTHOR_DATE
    git init -b main
    git config http.receivepack false
    git config user.name Test
    git config user.email test@example.org
    # A and its bad-pin probe use the previous layout. B moves both the
    # trusted path and the child, exercising switch and GRUB rollback.
    ${lib.concatMapStrings (v: ''
      git rm -rq --ignore-unmatch hosts kubernetes
      if [[ ${v} == b ]]; then
        infra=hosts/erebonia/kubernetes/infrastructure
        root=hosts/erebonia/kubernetes/workloads/pilot
      else
        infra=kubernetes/infrastructure/erebonia
        root=kubernetes/clusters/erebonia
      fi
      mkdir -p "$infra" "$root"
      cp ${../../hosts/erebonia/kubernetes/infrastructure}/{platform,publisher-bindings}.yaml "$infra/"
      cp ${./flux-pilot}/pilot.yaml "$infra/"
      sed "s|./hosts/erebonia/kubernetes/workloads/pilot|./$root|" ${./flux-pilot}/pilot-root.yaml >"$infra/pilot-root.yaml"
      cat >"$infra/kustomization.yaml" <<'YAML'
      apiVersion: kustomize.config.k8s.io/v1beta1
      kind: Kustomization
      resources: [platform.yaml, publisher-bindings.yaml, pilot.yaml, pilot-root.yaml]
      YAML
      ${
        if v == "wrong"
        then ''
          IMAGE=${wrong} bash ${./flux-render.sh} ${image "b"}/template >"$root/deployment.yaml"
        ''
        else ''
          cp ${image v}/deployment.yaml "$root/"
        ''
      }
      git add "$infra" "$root"
      git commit -m ${v}
      mkdir -p "$out/${v}"
      git rev-parse HEAD >"$out/${v}/revision"
      cp -r .git "$out/${v}/proof.git"
    '') ["a" "b" "wrong"]}
  '';
  revision = v: builtins.hashString "sha1" v;
in
  pkgs.testers.runNixOSTest {
    name = "flux-generation";
    nodes.machine = {
      config,
      lib,
      ...
    }: let
      version =
        if config.services.flux.git.revision == revision "a"
        then "a"
        else "b";
      # Bind the generated Git commit and the VM's ephemeral TLS certificate
      # without importing build outputs or embedding a server key in the store.
      template = config.services.flux.git.source;
      roots = "/run/proof-git/root-${version}.json";
    in {
      imports = [
        ../lib/test-minimal-base.nix
        ../../hosts/erebonia/k3s/flux.nix
      ];
      _module.args.self = {};
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 10240;
        useBootLoader = true;
      };
      boot.growPartition = true;
      virtualisation.fileSystems."/".autoResize = true;
      boot.loader.grub.enable = true;
      boot.loader.timeout = 1;
      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        images = [config.services.k3s.package.airgap-images];
        disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
        manifests.flux-root.source = lib.mkForce roots;
      };
      services.flux.git = {
        enable = true;
        revision = lib.mkDefault (revision "a");
        infrastructurePath = lib.mkIf (version == "a") (lib.mkForce "./kubernetes/infrastructure/erebonia");
        url = "https://10.42.0.1/proof.git";
      };
      specialisation.b.configuration.services.flux.git.revision = revision "b";
      environment.systemPackages = [pkgs.jq];
      environment.etc."proof/a".source = image "a";
      environment.etc."proof/b".source = image "b";
      environment.etc."proof/render".source = ./flux-render.sh;
      environment.etc."proof/wrong".text = wrong;
      # Independent, read-only Distribution v2 subset for native kubelet pulls.
      systemd.services.registry = {
        serviceConfig = {
          User = "nginx";
          RuntimeDirectory = "registry";
          RuntimeDirectoryPreserve = "yes";
        };
        script = ''
          cd /run/registry
          exec ${pkgs.nginx}/bin/nginx -p /run/registry -e stderr -c ${pkgs.writeText "registry.conf" ''
            daemon off;
            pid /run/registry/nginx.pid;
            events {}
            http {
              access_log /run/registry/access;
              server {
                listen 127.0.0.1:5000;
                root /run/registry;
                location = /v2/ { return 200 "{}"; }
                location ~ ^/v2/proof/manifests/(sha256:[a-f0-9]+)$ {
                  default_type application/vnd.docker.distribution.manifest.v2+json;
                  add_header Docker-Content-Digest $1;
                }
                location /v2/proof/blobs/ { default_type application/octet-stream; }
              }
            }
          ''}
        '';
      };
      environment.etc."remotes".source = remote;
      system.activationScripts.gitFixture.deps = ["users"];
      system.activationScripts.gitFixture.text = ''
        if [ ! -e /run/proof-git/ca.crt ]; then
          mkdir -p /run/proof-git
          (
            cd /run/proof-git
            ${pkgs.openssl}/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
              -keyout server.key -out ca.crt -subj /CN=proof -addext subjectAltName=IP:10.42.0.1
            chown nginx:nginx server.key
            ${pkgs.openssl}/bin/openssl req -x509 -key server.key -days 2 \
              -out untrusted.crt -subj /CN=other -addext subjectAltName=IP:10.42.0.1
            cp ca.crt server.crt
          )
        fi
        ${pkgs.jq}/bin/jq --rawfile ca /run/proof-git/ca.crt --arg rev "$(cat ${remote}/${version}/revision)" '
          (.items[] | select(.kind == "Secret").stringData."ca.crt") = $ca |
          (.items[] | select(.kind == "GitRepository").spec.ref.commit) = $rev
        ' ${template} >${roots}.tmp
        mv ${roots}.tmp ${roots}
      '';
      # The driver controls Git availability independently of system startup.
      services.fcgiwrap.instances.git.socket = {
        user = "nginx";
        group = "nginx";
      };
      systemd.services.nginx.wantedBy = lib.mkForce [];
      services.nginx = {
        enable = true;
        virtualHosts.proof = {
          onlySSL = true;
          sslCertificate = "/run/proof-git/server.crt";
          sslCertificateKey = "/run/proof-git/server.key";
          locations."/".extraConfig = ''
            include ${pkgs.nginx}/conf/fastcgi_params;
            fastcgi_param SCRIPT_FILENAME ${pkgs.gitMinimal}/libexec/git-core/git-http-backend;
            fastcgi_param GIT_PROJECT_ROOT /run/published;
            fastcgi_param GIT_HTTP_EXPORT_ALL 1;
            # fcgiwrap reads these three root-owned, immutable Git directories.
            fastcgi_param GIT_CONFIG_COUNT 3;
            fastcgi_param GIT_CONFIG_KEY_0 safe.directory;
            fastcgi_param GIT_CONFIG_VALUE_0 ${remote}/a/proof.git;
            fastcgi_param GIT_CONFIG_KEY_1 safe.directory;
            fastcgi_param GIT_CONFIG_VALUE_1 ${remote}/b/proof.git;
            fastcgi_param GIT_CONFIG_KEY_2 safe.directory;
            fastcgi_param GIT_CONFIG_VALUE_2 ${remote}/wrong/proof.git;
            fastcgi_param PATH_INFO $uri;
            fastcgi_pass unix:/run/fcgiwrap-git.sock;
          '';
        };
      };
    };
    testScript = builtins.readFile ./flux-generation.py;
  }
