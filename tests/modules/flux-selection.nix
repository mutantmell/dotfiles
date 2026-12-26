# Produce an image and matching manifest for one disposable Git commit.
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
  pkgs.runCommand "flux-fixture-${version}" {
    nativeBuildInputs = [pkgs.python3];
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
    sha256sum image.tar ref >checksums
  ''
