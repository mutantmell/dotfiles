# Produce an image and matching manifest for one disposable Git commit.
{
  pkgs,
  version,
}: let
  name = "127.0.0.1:5000/proof";
  image = pkgs.dockerTools.buildImage {
    inherit name;
    tag = version;
    copyToRoot = pkgs.buildEnv {
      name = "proof-root";
      paths = [pkgs.busybox (pkgs.writeTextDir "version" version)];
    };
  };
in
  pkgs.runCommand "flux-fixture-${version}" {
    nativeBuildInputs = [pkgs.python3];
  } ''
    set -euo pipefail
    mkdir "$out"
    cd "$out"
    python ${../../lib/common/cluster/local-images/archive-ref.py} ${name}:${version} meta <${image}
    python ${../../lib/common/cluster/local-images/stream-oci.py} meta <${image} | tar xf -
    cp meta/ref .
    echo ${version} >version
    mkdir manifests
    cp meta/manifest "manifests/$(cut -d@ -f2 ref)"
    for blob in blobs/sha256/*; do mv "$blob" "blobs/sha256:''${blob##*/}"; done
    cat >template <<YAML
    apiVersion: apps/v1
    kind: Deployment
    metadata:
      name: proof
      namespace: flux-pilot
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
          automountServiceAccountToken: false
          securityContext:
            runAsNonRoot: true
            runAsUser: 1000
            seccompProfile: {type: RuntimeDefault}
          containers:
            - name: proof
              image: @IMAGE@
              imagePullPolicy: IfNotPresent
              securityContext:
                allowPrivilegeEscalation: false
                capabilities: {drop: ["ALL"]}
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
    IMAGE=$(cat ref) bash ${./flux-render.sh} template >deployment.yaml
  ''
