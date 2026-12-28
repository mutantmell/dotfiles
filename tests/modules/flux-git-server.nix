# Serve a disposable Git remote and Helm repository on the pod gateway.
{
  pkgs,
  remote,
  chartRepo,
  template,
}: {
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
}
