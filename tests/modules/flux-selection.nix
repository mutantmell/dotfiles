# A small, closed set of registry responses for the disposable node.
{
  pkgs,
  version,
}: let
  name = "localhost/proof";
  image = pkgs.dockerTools.buildLayeredImage {
    inherit name;
    tag = version;
    contents = [pkgs.busybox (pkgs.writeTextDir "version" version)];
  };
in
  pkgs.runCommand "selection-${version}" {
    nativeBuildInputs = [pkgs.python3 pkgs.jq];
  } ''
    set -euo pipefail
    mkdir "$out"
    cd "$out"
    python ${../../kubernetes/archive-ref.py} ${name}:${version} meta <${image}
    python ${../../kubernetes/stream-oci.py} meta <${image} >image.tar
    cp meta/ref .
    echo ${version} >version
    cat >deployment.yaml <<YAML
    apiVersion: apps/v1
    kind: Deployment
    metadata:
      name: proof
      namespace: default
    spec:
      replicas: 1
      strategy:
        type: Recreate
      selector:
        matchLabels: {app: proof}
      template:
        metadata:
          labels: {app: proof}
        spec:
          terminationGracePeriodSeconds: 1
          containers:
            - name: proof
              image: $(cat ref)
              imagePullPolicy: Never
              command:
                - /bin/sh
                - -ec
                - |
                  test "\$(cat /version)" = ${version}
                  echo ${version} >> /data/history
                  exec sleep 86400
              volumeMounts:
                - name: data
                  mountPath: /data
          volumes:
            - name: data
              persistentVolumeClaim:
                claimName: proof
    YAML
    if grep -F '$'{ deployment.yaml; then exit 1; fi
    tar --mtime=@1 --owner=0 --group=0 -czf layer deployment.yaml
    printf '{}' >config
    digest() { echo "sha256:$(sha256sum "$1" | cut -d' ' -f1)"; }
    descriptor() {
      jq -cn --arg t "$2" --arg d "$(digest "$1")" --argjson s "$(stat -c %s "$1")" \
        '{mediaType:$t, digest:$d, size:$s}'
    }
    jq -cn --argjson c "$(descriptor config application/vnd.cncf.flux.config.v1+json)" \
      --argjson l "$(descriptor layer application/vnd.cncf.flux.content.v1.tar+gzip)" \
      '{schemaVersion:2,mediaType:"application/vnd.oci.image.manifest.v1+json",config:$c,layers:[$l]}' >manifest
    digest manifest >digest
    mkdir blobs manifests
    cp manifest "manifests/$(cat digest)"
    for f in config layer; do cp "$f" "blobs/$(digest "$f")"; done
    rm -r meta manifest config layer deployment.yaml
    sha256sum blobs/* manifests/* image.tar ref digest version >checksums
  ''
