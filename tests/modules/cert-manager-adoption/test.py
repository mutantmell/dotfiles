# The NixOS driver supplies machine and subtest and type-checks both.
# ruff: noqa: F821
import json
from datetime import timedelta

shell = """
set -eo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
k() { k3s kubectl "$@"; }
ks() { k -n kube-system "$@"; }
flux() { k -n flux-system "$@"; }
pub() { k -n flux-platform "$@"; }
cm() { k -n cert-manager "$@"; }
"""
profile = "/nix/var/nix/profiles/system"
in_place = bool("@inPlace@")


def run(command: str) -> str:
    return machine.succeed(shell + command, timeout=timedelta(minutes=6)).strip()


def wait(command: str, seconds: int = 240) -> None:
    machine.wait_until_succeeds(shell + command, timeout=timedelta(seconds=seconds))


def ready() -> None:
    machine.wait_for_unit("k3s.service")
    machine.wait_for_unit("nginx.service")
    machine.wait_for_unit("test-ca.service")
    wait("k get --raw /api/v1/nodes/machine/proxy/healthz | grep -q '^ok'", seconds=420)
    run("""
        k wait --for=condition=Ready node/machine --timeout=180s
        flux wait --for=create deployment/helm-controller --timeout=180s
        flux rollout status deployment/helm-controller --timeout=180s
    """)


def stage(phase: str) -> None:
    system = baseline if phase == "legacy" else baseline + "/specialisation/" + phase
    run(f"""
        nix-env -p {profile} --set $(readlink -f {system})
        {profile}/bin/switch-to-configuration boot
        test {profile} -ef {system}
    """)


def continuity() -> str:
    return run("""
        cat /proc/sys/kernel/random/boot_id
        systemctl is-active k3s
        systemctl show -p InvocationID -p MainPID k3s
        k -n flux-pilot get pod -l app=git-pilot -o json |
          jq -ec 'select((.items|length)==1) | .items[0] |
            select(.metadata.deletionTimestamp==null and .status.containerStatuses[0].ready) |
            [.metadata.uid,.status.containerStatuses[0].containerID]'
    """)


def boot(phase: str) -> None:
    machine.shutdown()
    machine.start()
    run(f"test /run/booted-system -ef {profile}; test $(cat /etc/phase) = {phase}")
    if phase != "rescue":
        ready()


def history(revision: int, status: str = "deployed") -> None:
    entries = json.loads(run("helm history cert-manager -n cert-manager -o json"))
    print("Helm", [(entry["revision"], entry["status"]) for entry in entries])
    assert [int(entry["revision"]) for entry in entries] == list(range(1, revision + 1))
    assert entries[-1]["status"] == status


def issuance() -> None:
    run("""
        k wait --for=create clusterissuer/step-ca --timeout=150s
        k wait --for=condition=Ready clusterissuer/step-ca --timeout=120s
        mkdir -p /var/lib/sentinel
        echo persistent >/var/lib/sentinel/token
        k apply -f /etc/sentinel.yaml
        cm wait --for=condition=Ready certificate/test --timeout=180s
    """)


def root_ready(phase: str, name: str, count: int) -> None:
    wait(f"""
        flux get kustomization/{name} -o json |
          jq -e --arg revision "sha1:$(cat /var/lib/proof/{phase})" '
            .status.lastAppliedRevision==$revision and (.status.inventory.entries | length)=={count} and
            (.metadata.generation as $g | any(.status.conditions[];
              .type=="Ready" and .status=="True" and .observedGeneration==$g))'
    """)


def source_ready(phase: str) -> None:
    wait(f"""
        flux get gitrepository/nixos -o json |
          jq -e --arg rev "$(cat /var/lib/proof/{phase})" '
            .spec.ref.commit==$rev and .status.artifact.revision==("sha1:"+$rev) and
            (.metadata.generation as $g | any(.status.conditions[];
              .type=="Ready" and .status=="True" and .observedGeneration==$g))'
    """)


def issuer_marker(upgraded: bool = False) -> None:
    marker = run("k get clusterissuer/step-ca -o jsonpath='{.metadata.annotations.rehearsal}'")
    assert marker == ("upgrade" if upgraded else ""), marker


def identity(*, capture: bool = False) -> str:
    # Return only public identities. Keep all key comparisons inside the guest.
    run("""
        k wait --for=condition=Ready clusterissuer/step-ca --timeout=90s
        cm wait --for=condition=Ready certificate/test --timeout=90s
        cm wait --for=condition=Available deploy --all --timeout=120s
        cmctl check api --wait=1m
        cm get secret step-ca-acme-account-key test -o json |
          jq -er '.items[]|.data["tls.key"] // error("no private key")' | sha256sum >/tmp/check
    """)
    if capture:
        run("test ! -e /var/lib/key-check; install -m 600 /tmp/check /var/lib/key-check")
    else:
        run("cmp /var/lib/key-check /tmp/check")
    return run("""
        cm get deploy,certificate,secret -o json |
          jq -r '.items[]|select(.type!="helm.sh/release.v1" or .metadata.name=="sh.helm.release.v1.cert-manager.v1")|
            [.kind,.metadata.name,.metadata.uid]|@tsv' | sort
        k get clusterissuer/step-ca -o json | jq -ecS '[.metadata.uid,.status.acme.uri,.spec.acme]'
        k get crds -o json | jq -er '[.items[]|select(.metadata.name|endswith("cert-manager.io"))|.metadata.uid] |
          select(length==6) | sort[]'
        k get pvc sentinel -o json | jq -er 'select(.status.phase=="Bound")|.metadata.uid'
        test "$(cat /var/lib/sentinel/token)" = persistent
        cm get secret test -o jsonpath='{.data.tls\\.crt}' | base64 -d >/tmp/chain
        openssl verify -CAfile /var/lib/test-ca/certs/root_ca.crt -untrusted /tmp/chain -verify_hostname test.example /tmp/chain
    """)


def renew() -> None:
    previous = run("cm get certificate/test -o jsonpath='{.status.revision}'")
    run("cmctl renew test -n cert-manager")
    wait(f"cm get certificate/test -o json | jq -e '.status.revision > {int(previous)}'")


def retired() -> None:
    run(r"""
        cd /var/lib/rancher/k3s/server
        for file in manifests/{cert-manager,stepca-clusterissuer}.yaml static/charts/cert-manager.tgz; do
          test ! -L "$file" && test ! -e "$file" || exit 1
        done
        if grep -E '/(stepca-clusterissuer.yaml|cert-manager.(yaml|tgz))' /etc/tmpfiles.d/*.conf; then exit 1; fi
        remaining=$(ks get addon/stepca-clusterissuer addon/cert-manager helmcharts.helm.cattle.io/cert-manager \
          job/helm-install-cert-manager job/helm-delete-cert-manager sa/helm-cert-manager \
          secret/chart-values-cert-manager configmap/chart-content-cert-manager --ignore-not-found -o name)
        test -z "$remaining"
        remaining=$(k get clusterrolebinding/helm-kube-system-cert-manager --ignore-not-found -o name)
        test -z "$remaining"
    """)


def rescue() -> None:
    stage("rescue")
    boot("rescue")
    run("""
        test "$(systemctl show k3s -p LoadState --value)" = masked
        test "$(systemctl show k3s -p ActiveState --value)" = inactive
        systemctl stop nginx
        mkdir -p /backup
    """)


def backup() -> None:
    rescue()
    run("""
        mkfs.ext4 -q /dev/disk/by-id/virtio-restore
        mount /dev/disk/by-id/virtio-restore /backup
        chmod 700 /backup
        cd /backup
        cp -a /var/lib/rancher/k3s /var/lib/sentinel /etc/machine-id /etc/rancher .
        test -s k3s/server/token
        test -s k3s/server/db/state.db
        sha256sum k3s/server/{db/state.db,token} rancher/k3s/k3s.yaml machine-id sentinel/token >checksums
        cd /
        umount /backup
    """)
    stage("legacy")
    boot("legacy")
    assert identity() == initial
    history(1)


def restore() -> None:
    run("echo post-backup >/var/lib/sentinel/token; k create configmap post-backup --from-literal=lost=true")
    rescue()
    run("""
        mount -o ro /dev/disk/by-id/virtio-restore /backup
        cd /backup
        sha256sum -c checksums
        cmp /etc/machine-id machine-id
        mv /var/lib/rancher/k3s /var/lib/abandoned-server
        mv /var/lib/sentinel /var/lib/abandoned-sentinel
        mv /etc/rancher /etc/abandoned-rancher
        cp -a k3s /var/lib/rancher/
        cp -a sentinel /var/lib/
        cp -a rancher /etc/
        cd /var/lib/rancher/k3s/server
        cmp token /backup/k3s/server/token
        cmp db/state.db /backup/k3s/server/db/state.db
        for file in manifests/{cert-manager,stepca-clusterissuer}.yaml static/charts/cert-manager.tgz; do
          test -L "$file"
          test "$file" -ef "/backup/k3s/server/$file"
        done
        test ! -L manifests/flux-platform.yaml
        test ! -L manifests/flux-platform-roots.yaml
        umount /backup
    """)
    stage("legacy")
    boot("legacy")
    run("""
        ks wait --for=condition=complete job/helm-install-cert-manager --timeout=120s
        ks get helmcharts.helm.cattle.io cert-manager -o json |
          jq -e '.metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]==null'
        ks get addon/stepca-clusterissuer addon/cert-manager
        remaining=$(pub get helmrelease --ignore-not-found -o name)
        test -z "$remaining"
        remaining=$(flux get kustomization/cert-manager kustomization/issuers --ignore-not-found -o name)
        test -z "$remaining"
        remaining=$(k get configmap/post-backup --ignore-not-found -o name)
        test -z "$remaining"
    """)
    history(1)
    issuer_marker()
    # Restored readiness conditions can predate the current webhook endpoint.
    run("cmctl check api --wait=3m")
    renew()
    assert identity() == initial


def admission() -> None:
    wait("""
        k get validatingadmissionpolicy isolate-platform publish-platform -o json |
          jq -e 'all(.items[]; .status.observedGeneration==.metadata.generation and
              (.status.typeChecking.expressionWarnings|length)==0)'
    """)
    run("""
        k get validatingadmissionpolicybinding publish-platform isolate-platform
        remaining=$(flux get kustomization/cert-manager kustomization/issuers --ignore-not-found -o name)
        test -z "$remaining"
        for id in nixos publish-platform publish-issuers; do
          denied() {
            response=$(k --as="system:serviceaccount:flux-system:$id" auth can-i "$@" || true)
            test "$response" = no
          }
          denied impersonate serviceaccounts/install-platform -n flux-platform
          denied create serviceaccounts/install-platform --subresource=token -n flux-platform
          denied patch gitrepositories/nixos -n flux-system
          denied patch kustomizations/cert-manager -n flux-system
          denied create kustomizations -n flux-system
          denied patch validatingadmissionpolicies/publish-platform
          if test "$id" != publish-platform; then
            denied create helmreleases -n flux-platform
            denied patch ocirepositories -n flux-platform
          fi
        done
    """)
    publish = "pub --as=system:serviceaccount:flux-system:publish-platform create --dry-run=server -f "
    run(publish + "/etc/release.yaml")
    wait("""
        if sed 's/serviceAccountName: install-platform/serviceAccountName: other/' /etc/release.yaml |
          """ + publish + """- >/tmp/answer 2>&1; then exit 1; fi
        grep -F publish-platform /tmp/answer
    """)
    pod_denied()


def pod_denied() -> None:
    wait("""
        if pub create --dry-run=server -f - >/tmp/answer 2>&1 <<'YAML'
apiVersion: v1
kind: Pod
metadata: { name: probe }
spec:
  serviceAccountName: install-platform
  securityContext: { runAsNonRoot: true, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: probe
      image: registry.k8s.io/pause:3.10
      securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }
YAML
        then exit 1; fi
        grep -F isolate-platform /tmp/answer
    """)


def protected() -> None:
    pod_denied()
    run("""
        deny() {
          if pub "$@" --dry-run=server >/tmp/answer 2>&1; then return 1; fi
          grep -F publish-platform /tmp/answer
        }
        for field in serviceAccountName releaseName storageNamespace targetNamespace; do
          deny patch helmrelease cert-manager --type=merge -p "{\\"spec\\":{\\"$field\\":\\"other\\"}}"
        done
        deny delete helmrelease cert-manager
        pub patch helmrelease cert-manager --dry-run=server --type=merge -p '{"spec":{"suspend":true}}'
    """)


def healthy(phase: str, revision: int) -> None:
    source_ready(phase)
    root_ready(phase, "cert-manager", 2)
    root_ready(phase, "issuers", 1)
    retired()
    history(revision)
    issuer_marker(phase == "upgrade")
    run(r"""
        pub get ocirepository/cert-manager-v1-20-2 -o json |
          jq -e --arg digest "sha256:$(sha256sum /etc/chart.tgz | cut -d' ' -f1)" '.status.artifact.digest==$digest'
        pub wait --for=condition=Ready helmrelease/cert-manager --timeout=120s
        cm rollout status deploy/cert-manager --timeout=120s
        helm get manifest cert-manager -n cert-manager >/tmp/render
        helm get hooks cert-manager -n cert-manager >>/tmp/render
        jq -r 'to_entries[] | "quay.io/jetstack/cert-manager-\(.key)@\(.value.digest)"' /etc/pins.json |
          while read -r image; do grep -F "$image" /tmp/render; done
    """)
    wait(r"""cm get pods -o json |
      jq -e --slurpfile pins /etc/pins.json '
        [.items[] | select(.metadata.deletionTimestamp==null and .status.phase=="Running") |
         .status.containerStatuses[0].imageID] as $running |
        all(("controller","cainjector","webhook"); . as $name |
          ($running | index("quay.io/jetstack/cert-manager-"+$name+"@"+$pins[0][$name].digest))!=null)'""")


def trigger(object_name: str) -> None:
    run(f"flux annotate --overwrite {object_name} reconcile.fluxcd.io/requestedAt=$(cat /proc/sys/kernel/random/uuid)")


def broken_release() -> None:
    run("""
        yq 'select(.metadata.name=="cert-manager") | .metadata.name="broken" |
          .spec.path="./broken" | .spec.timeout="45s"' /etc/roots.yaml | k create -f -
    """)
    broken_at("adopt")


def broken_at(phase: str) -> None:
    # A retry temporarily reports Ready=Unknown. Require the terminal result
    # for the selected revision and verify the actual chart failure too.
    wait(f"""
        flux get kustomization/broken -o json |
          jq -e --arg rev "sha1:$(cat /var/lib/proof/{phase})" '
            .status.lastAttemptedRevision==$rev and
            any(.status.conditions[]; .type=="Ready" and .status=="False")'
    """)
    run("""
        pub get helmrelease/broken -o json |
          jq -e 'any(.status.conditions[]; .status=="False" and
            (.message | contains("intentional rehearsal failure")))'
    """)


def remove_broken() -> None:
    # Pruning is disabled. Prove deleting the independent root leaves its
    # inventory protected, then fence the orphan until isolated teardown.
    run("""
        flux delete kustomization/broken
        pub patch helmrelease broken --type=merge -p '{"spec":{"suspend":true}}'
        pub get helmrelease/broken ocirepository/broken
        if pub delete helmrelease broken --dry-run=server >/tmp/answer 2>&1; then exit 1; fi
        grep -F publish-platform /tmp/answer
    """)


def interrupted_adoption() -> None:
    # Git remains reachable. No cached OCI artifact exists on this first boot.
    source_ready("adopt")
    wait("""
        pub get ocirepository/cert-manager-v1-20-2 -o json |
          jq -e 'any(.status.conditions[]; .status=="False" and (.message | contains("503")))'
    """)
    run("""
        pub wait --for=create helmrelease/cert-manager --timeout=60s
        flux patch kustomization issuers --type=merge -p '{"spec":{"suspend":true}}'
        flux patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":true}}'
        pub patch helmrelease cert-manager --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":true}}'
        rm /var/lib/proof/interrupt
        pub annotate --overwrite ocirepository/cert-manager-v1-20-2 reconcile.fluxcd.io/requestedAt=$(cat /proc/sys/kernel/random/uuid)
        pub wait --for=condition=Ready ocirepository/cert-manager-v1-20-2 --timeout=120s
        flux patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":false}}'
    """)
    retired()
    history(1)
    assert identity() == initial
    run("""
        pub get helmrelease cert-manager -o json | jq -e '.spec.suspend==true'
        pub patch helmrelease cert-manager --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":false}}'
    """)
    root_ready("adopt", "cert-manager", 2)
    run("flux patch kustomization issuers --type=merge -p '{\"spec\":{\"suspend\":false}}'")


def fail_chart(revision: int) -> None:
    # Inject the fault in the disposable root and let Flux apply the broken
    # HelmRelease. A direct patch to the release could race drift repair.
    run("""
        flux patch kustomization cert-manager --type=merge -p '{
          "spec":{"timeout":"45s","patches":[{"target":{"kind":"HelmRelease","name":"cert-manager"},
          "patch":"- op: replace\\n  path: /spec/values/replicaCount\\n  value: -1"}]}}'
    """)
    wait(f"cm get secret sh.helm.release.v1.cert-manager.v{revision} "
         "-o json | jq -e '.metadata.labels.status == \"failed\"'")
    history(revision, "failed")
    wait("""
        flux get kustomization/cert-manager -o json |
          jq -e '.metadata.generation as $g | any(.status.conditions[];
            .type=="Ready" and .status=="False" and .observedGeneration==$g)'
    """)
    trigger("kustomization/issuers")
    wait("""
        flux get kustomization/issuers -o json |
          jq -e 'any(.status.conditions[]; .type=="Ready" and .status=="False" and .reason=="DependencyNotReady")'
    """)
    run("""
        flux patch kustomization issuers --type=merge -p '{"spec":{"suspend":true}}'
        flux patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":true}}'
        pub patch helmrelease cert-manager --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":true}}'
    """)
    retired()
    assert identity() == initial


def recover() -> None:
    source_ready("adopt")
    run("""
        flux patch kustomization cert-manager --type=merge -p '{"spec":{"patches":null,"timeout":"10m","suspend":false}}'
    """)
    wait("""
        pub get helmrelease/cert-manager -o json | jq -e '.spec.suspend and .spec.values.replicaCount==1'
    """)
    run("""
        pub wait --for=condition=Ready ocirepository/cert-manager-v1-20-2 --timeout=90s
        pub patch helmrelease cert-manager --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":false}}'
    """)
    # The publisher can still report the previous stalled release after
    # Helm recovers. Recheck health now instead of waiting a full interval.
    wait("""
        pub get helmrelease/cert-manager -o json |
          jq -e '.metadata.generation as $g | any(.status.conditions[];
            .type=="Ready" and .status=="True" and .observedGeneration==$g)'
    """)
    trigger("kustomization/cert-manager")
    root_ready("adopt", "cert-manager", 2)
    run("flux patch kustomization issuers --type=merge -p '{\"spec\":{\"suspend\":false}}'")
    healthy("adopt", 6)


machine.start()
try:
    ready()
    baseline = run("readlink -f /run/current-system")
    legacy = run("cat /etc/phase") == "legacy"
    source_ready("stage")
    if legacy:
        with subtest("Establish the legacy chart and real ACME account"):
            run("""
                ks wait --for=create job/helm-install-cert-manager --timeout=120s
                ks wait --for=condition=complete job/helm-install-cert-manager --timeout=240s
                cmp /var/lib/rancher/k3s/server/static/charts/cert-manager.tgz /etc/chart.tgz
            """)
            history(1)
            issuance()
            issuer_marker()
            initial = identity(capture=True)
            renew()
            assert identity() == initial
        with subtest("Freeze writes and verify recovery inputs on independent media"):
            backup()
        with subtest("Retire both legacy writers under guard before publishing"):
            root_ready("stage", "nixos", 1)
            run("k -n flux-pilot rollout status deployment/git-pilot --timeout=120s")
            running = continuity()
            machine.copy_from_host("@retire@", "/tmp/retire.sh")
            worker = "bash /tmp/retire.sh"
            inputs = "/etc/guard.yaml /var/lib/proof/legacy-issuer.yaml"
            marker = "/var/lib/rancher/k3s/server/manifests/flux-platform-roots.yaml.skip"
            machine.fail(shell + f"{worker} --apply {inputs}")  # Missing skip marker
            run(f"{worker} --check {inputs}")
            migrate = "cd /tmp/migration && bash scripts/lib/migrate-cert-manager.sh"
            if in_place:
                machine.copy_from_host("@migrate@", "/tmp/migrate.sh")
                run("""
                    mkdir -p /tmp/migration/{scripts/lib,docs/operations}
                    cd /tmp/migration
                    cp /tmp/migrate.sh scripts/lib/migrate-cert-manager.sh
                    cp /tmp/retire.sh scripts/lib/retire-cert-manager.sh
                    cp /etc/guard.yaml docs/operations/retire-cert-manager.yaml
                    cp -r /var/lib/proof/kubernetes .
                    cp /var/lib/proof/legacy-issuer.yaml kubernetes/clusters/erebonia/issuers/step-ca.yaml
                    cp /etc/release.yaml kubernetes/bases/cert-manager/release.yaml
                """)
                run(f"{migrate} --prepare")
                machine.fail(shell + f"{migrate} --apply")  # No new manifests yet
                run(f"""
                    test -f {marker}
                    nix-env -p {profile} --set $(readlink -e {baseline}/specialisation/adopt)
                    {profile}/bin/switch-to-configuration switch
                    cmp /etc/roots.yaml /var/lib/rancher/k3s/server/manifests/flux-platform-roots.yaml
                """)
                assert continuity() == running
                source_ready("adopt")
                root_ready("adopt", "nixos", 1)
                admission()
            else:
                run(f"touch {marker}")
                stage("stage")
            run(f"{worker} --check {inputs}")
            # Change only the checker's view of live API responses. Never
            # publish a real chart override or tamper with the actual Job.
            for query, edit, reason in [
                ("get helmcharts.helm.cattle.io cert-manager ", '.spec.set={"replicaCount": 3}', "unexpected HelmChart"),
                ("get job/helm-install-cert-manager ", '.metadata.ownerReferences[0].uid="foreign"', "unexpected installer"),
                ("get clusterissuers.cert-manager.io -A ", ".items += [.items[0]]", "unexpected AddOn inventory"),
            ]:
                status, output = machine.execute(shell + f"""
                    k3s() {{
                        if [[ "$*" == *"{query}"* ]]; then
                            command k3s "$@" | jq '{edit}'
                        else
                            command k3s "$@"
                        fi
                    }}
                    export -f k3s
                    {worker} --check {inputs} 2>&1
                """)
                assert status != 0 and reason in output, output
            history(1)
            assert identity() == initial
            if in_place:
                run(f"""
                    touch /var/lib/proof/interrupt
                    (set +e; {migrate} --apply; echo $? >/tmp/result) >/tmp/apply.log 2>&1 </dev/null &
                """)
                wait(f"test ! -e {marker} || test -e /tmp/result")
                run(f"cat /tmp/apply.log; test ! -e {marker}")
            else:
                run(f"{worker} --apply {inputs}")
                machine.fail(shell + f"{worker} --apply {inputs}")
                run(f"unlink {marker}")
                boot("stage")
            retired()
            history(1)
            assert identity() == initial
    if not in_place:
        with subtest("Staging accepts the real release and rejects privilege escalation"):
            retired()
            source_ready("stage")
            root_ready("stage", "nixos", 1)
            admission()
    with subtest("Publish the dedicated cert-manager and issuer roots"):
        if in_place and legacy:
            wait("ks get addon/flux-platform-roots", seconds=75)
        else:
            if legacy:
                run("touch /var/lib/proof/interrupt")
            stage("adopt")
            boot("adopt")
        if legacy:
            interrupted_adoption()
            if in_place:
                wait("test -s /tmp/result")
                run('cat /tmp/apply.log; test "$(cat /tmp/result)" = 0')
                machine.fail(shell + f"{migrate} --apply")
        revision = 2 if legacy else 1
        healthy("adopt", revision)
        protected()
        if not legacy:
            issuance()
            initial = identity(capture=True)
        renew()
        assert identity() == initial
    if legacy:
        if in_place:
            assert continuity() == running
        with subtest("Remove the temporary guard and reboot with Flux as the sole writer"):
            run("k delete -f /etc/guard.yaml")
            boot("adopt")
            healthy("adopt", 2)
            assert identity() == initial
        with subtest("Automatic recovery after loss of Git"):
            run("systemctl stop nginx")
            trigger("gitrepository/nixos")
            run("flux wait --for=condition=Ready=false gitrepository/nixos --timeout=120s")
            assert identity() == initial
            run("systemctl start nginx")
            source_ready("adopt")
        with subtest("An unrelated chart failure does not block the issuer at a new SHA"):
            broken_release()
            stage("upgrade")
            boot("upgrade")
            healthy("upgrade", 3)
            broken_at("upgrade")
            assert identity() == initial
            remove_broken()
        with subtest("Return to the first compatible generation without changing owners"):
            stage("adopt")
            boot("adopt")
            healthy("adopt", 4)
            assert identity() == initial
        with subtest("A failed cert-manager upgrade blocks issuer reconciliation until recovery"):
            fail_chart(5)
            recover()
            renew()
            assert identity() == initial
        with subtest("Fence both writers and restore the complete legacy checkpoint offline"):
            fail_chart(7)
            restore()
except Exception:
    print(machine.execute(shell.replace("set -eo pipefail", "") + """
        systemctl --failed
        journalctl -b -u test-ca -u nginx -n 25
        k get pods -A
        k get gitrepository,kustomization,ocirepository,helmrelease -A
        k get clusterissuer,certificate,order,challenge -A
        cm logs deploy/cert-manager --tail=12
    """))
    raise
