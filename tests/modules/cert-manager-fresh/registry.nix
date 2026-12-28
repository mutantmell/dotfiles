# Serve the pinned OCI manifest and its original layers to source-controller.
{
  pkgs,
  package,
}: let
  fetch = kind: digest:
    pkgs.fetchurl {
      url = "https://quay.io/v2/jetstack/charts/cert-manager/${kind}/sha256:${digest}";
      sha256 = digest;
    };
  manifest = fetch "manifests" "294a761ca972ea11ae79b9219960ca13a5337a1cbb550604c151586d266159eb";
  config = fetch "blobs" "f5459fb648629f668de983e20d11293c143051e9d333e75da287d6aef9b981bf";
  provenance = fetch "blobs" "906f42c4e4e48ff41bbfa7cfbb144cda93cfb6ff94fe3f7e3798ad24ce10d177";
in
  pkgs.runCommand "rehearsal-oci" {nativeBuildInputs = [pkgs.jq];} ''
    export HOME=$TMPDIR
    publish() {
      base=$out/v2/$1
      mkdir -p "$base"/{blobs,manifests}
      shift
      for file; do
        hash=$(sha256sum "$file" | cut -d' ' -f1)
        ln -s "$file" "$base/blobs/sha256:$hash"
      done
      ln -s "$base/blobs/sha256:$hash" "$base/manifests/sha256:$hash"
      echo "sha256:$hash" >"$base/digest"
    }
    publish cert-manager ${config} ${provenance} ${package} ${manifest}
    for blob in $(jq -r '.config.digest,.layers[].digest' ${manifest}); do test -f "$base/blobs/$blob"; done

    # A separate, deliberately invalid chart. A real failing Helm installation
    # must not block unrelated dependencies at the same Git revision.
    cd "$TMPDIR"
    mkdir -p broken/templates
    echo '{"apiVersion":"v2","name":"broken","version":"0.1.0"}' >broken/Chart.yaml
    echo '{{ fail "intentional rehearsal failure" }}' >broken/templates/fail.yaml
    mkdir -p "$out/chart"
    cd "$out/chart"
    cp "$TMPDIR/broken/Chart.yaml" config
    tar --sort=name --owner=0 --group=0 --mtime=@1 -czf chart.tgz -C "$TMPDIR" broken
    descriptor() {
      jq -n --arg type "application/vnd.cncf.helm.$1" \
        --arg digest "sha256:$(sha256sum "$2" | cut -d' ' -f1)" \
        --argjson size "$(stat -c %s "$2")" '{mediaType:$type,digest:$digest,size:$size}'
    }
    jq -n --argjson config "$(descriptor config.v1+json config)" \
      --argjson layer "$(descriptor chart.content.v1.tar+gzip chart.tgz)" \
      '{schemaVersion:2,config:$config,layers:[$layer]}' >manifest
    publish broken "$PWD/config" "$PWD/chart.tgz" "$PWD/manifest"
  ''
