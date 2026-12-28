# The NixOS driver supplies machine, subtest and the network_only flag.
# ruff: noqa: F821
from datetime import timedelta

shell = """
set -eo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
k() { k3s kubectl "$@"; }
flux() { k -n flux-system "$@"; }
ks() { k -n kube-system "$@"; }
cd /tmp
"""
worker = "bash scripts/lib/migrate-virtualization.sh "
profile = "/nix/var/nix/profiles/system"
manifests = "/var/lib/rancher/k3s/server/manifests"


def run(cmd: str) -> str:
    return machine.succeed(shell + cmd, timeout=timedelta(minutes=20)).strip()


def wait(cmd: str) -> None:
    machine.wait_until_succeeds(shell + cmd, timeout=timedelta(minutes=10))


def platform() -> None:
    wait("k -n kubevirt get kubevirts.kubevirt.io/kubevirt -o json | jq -e '.status.phase==\"Deployed\"'")
    wait("k get nodes -o json | jq -e --arg resource devices.kubevirt.io/kvm -f /etc/handoff/scripts/lib/device-allocatable.jq")
    run("k -n kubevirt rollout status daemonset/virt-handler --timeout=120s")


def guest() -> None:
    if worker_only:
        return  # CI uses the pod network, independent of the macvtap peer.
    run("k create -f /etc/guest.yaml")
    wait("k -n dev-machines get vmi/traffic -o json | jq -e '.status.phase==\"Running\"'")
    wait("ip netns exec peer ping -c1 -W1 192.0.2.10")
    run("k delete -f /etc/guest.yaml --timeout=120s")


def worker_handoff() -> None:
    # This VM already serves a real Flux source and KubeVirt. The scheduler
    # dependency is exercised separately by woodpecker-integration.
    run(r"""
        ns=woodpecker-ci-workers
        vm=woodpecker-ci-worker
        path=/var/lib/rancher/k3s/server/manifests
        image=$(yq '.spec.volumes[0].containerDisk.image' /etc/guest.yaml)
        rev=$(flux get gitrepository/nixos -o jsonpath='{.spec.ref.commit}')
        flux create configmap "ci-$rev" --from-literal=ciWorker="$image"
        flux create configmap ci-selection --from-literal=ciSource="ci-$rev"
        flux get gitrepository/nixos -o json |
          jq --arg name "ci-$rev" '{apiVersion,kind,metadata:{name:$name},spec}' | flux create -f -
        k create namespace "$ns"
        k -n "$ns" create secret generic "$vm-cloud-init" --from-literal=userdata='#cloud-config'
        touch "$path/flux-woodpecker-worker-root.yaml.skip"
        sed 's/${ciSource}/ci-'"$rev"'/g' kubernetes/infrastructure/erebonia/ci/woodpecker-worker-root.yaml |
          yq '(select(.kind=="Kustomization") | .spec.sourceRef.name) = "nixos" |
              (select(.kind=="Kustomization") | .spec.dependsOn) = [{"name":"kubevirt"}]' \
          >"$path/flux-woodpecker-worker-root.yaml"
        export image
        yq '.spec.template.spec.domain.cpu.cores = 1 |
            .spec.template.spec.domain.resources.requests.memory = "256Mi" |
            .spec.template.spec.volumes[1].emptyDisk.capacity = "256Mi" |
            .spec.template.spec.volumes[0].containerDisk.image = strenv(image)' \
           kubernetes/clusters/erebonia/woodpecker-worker/worker.yaml > "$path/woodpecker-ci-worker-vm.yaml"
        k -n "$ns" wait --for=create "vmi/$vm" --timeout=180s
        k -n "$ns" wait --for=condition=Ready "vmi/$vm" --timeout=180s
        uid=$(k -n "$ns" get "vmi/$vm" -o jsonpath='{.metadata.uid}')
        source scripts/lib/migrate-ci.sh
        adopt_worker "$image"
        test "$uid" = "$(k -n "$ns" get "vmi/$vm" -o jsonpath='{.metadata.uid}')"
        # Transfer the infrastructure using a normal NixOS switch. Check
        # both publisher grants and the same VMI before testing replacement.
        bash scripts/lib/retire-flux-bootstrap.sh
        nix-env -p /nix/var/nix/profiles/system --set "$(cat /tmp/infra-system)"
        /nix/var/nix/profiles/system/bin/switch-to-configuration switch
        flux wait --for=create kustomization/ci-workloads --timeout=3m
        flux wait --for=condition=Ready kustomization/infrastructure kustomization/ci-workloads --timeout=5m
        flux get kustomization/woodpecker-worker -o json |
          jq -e '.metadata.labels["kustomize.toolkit.fluxcd.io/name"] == "ci-workloads"'
        k -n kubevirt get role/flux-kubevirt-health -o json |
          jq -e '.metadata.labels["kustomize.toolkit.fluxcd.io/name"] == "infrastructure"'
        test "$uid" = "$(k -n "$ns" get "vmi/$vm" -o jsonpath='{.metadata.uid}')"
        k -n "$ns" delete "vmi/$vm" --timeout=120s
        k -n "$ns" wait --for=create "vmi/$vm" --timeout=180s
        k -n "$ns" wait --for=condition=Ready "vmi/$vm" --timeout=180s
    """)


def owners() -> None:
    for root in ["multus-chart", "multus", "macvtap", "guest-network", "kubevirt-operator", "kubevirt"]:
        run(f"flux wait --for=condition=Ready kustomization/{root} --timeout=5m")
    run(f"""
        cd {manifests}
        for name in multus dev-machines-namespace macvtap-cni cluster-vlan51-nad kubevirt-operator kubevirt-cr; do
            test ! -L "$name.yaml" && test ! -e "$name.yaml" || exit 1
            found=$(ks get "addon/$name" --ignore-not-found -o name)
            test -z "$found"
        done
        found=$(ks get helmcharts.helm.cattle.io/multus validatingadmissionpolicy/hold-multus \
            validatingadmissionpolicybinding/hold-multus --ignore-not-found -o name)
        test -z "$found"
        test ! -e flux-network-roots.yaml.skip
        test ! -e flux-compute-roots.yaml.skip
        helm history multus -n kube-system -o json | jq -e '.[-1].revision==2 and .[-1].status=="deployed"'
    """)


machine.start()
try:
    with subtest("Legacy networking and KubeVirt API"):
        machine.wait_for_unit("k3s.service")
        run("test -c /dev/kvm")
        run("cp -rL /etc/handoff/* .")
        if worker_only:
            run("readlink -e /run/current-system/specialisation/infrastructure >/tmp/infra-system")
        wait("flux wait --for=condition=Ready gitrepository/nixos --timeout=10s")
        wait("ks rollout status daemonset/multus --timeout=10s")
        wait("k -n kubevirt get kubevirts.kubevirt.io/kubevirt")
        if not network_only:
            platform()
            guest()
        original = run("k -n kubevirt get kubevirts.kubevirt.io/kubevirt -o jsonpath='{.metadata.uid}'")
        run(worker + "--prepare")
        machine.fail(shell + worker + "--prepare")
        machine.fail(shell + worker + "--apply")
    with subtest("Activation holds both roots while staging the versioned chart"):
        if network_only:
            run("/run/current-system/specialisation/adopt/bin/switch-to-configuration test")
        else:
            run(f"""
                nix-env -p {profile} --set $(readlink -e /run/current-system/specialisation/adopt)
                {profile}/bin/switch-to-configuration switch
            """)
        run(f"""
            test -f {manifests}/flux-network-roots.yaml.skip
            test -f {manifests}/flux-compute-roots.yaml.skip
        """)
        wait("flux wait --for=condition=Ready kustomization/multus-chart --timeout=5s")
        run("flux wait --for=condition=Ready helmrepository/rke2-charts --timeout=30s")
        machine.fail(shell + worker + "--apply")
        run("""
            for id in publish-network publish-kubevirt; do
              test "$(k --as=system:serviceaccount:flux-system:$id auth can-i patch gitrepositories/nixos -n flux-system || true)" = no
              test "$(k --as=system:serviceaccount:flux-system:$id auth can-i get secrets -n dev-machines || true)" = no
            done
            # The ConfigMap name is allowed. The admission boundary must
            # still reject this exact name outside kube-system.
            k -n default create configmap macvtap-deviceplugin-config --dry-run=client -o yaml >outside.yaml
            if k --as=system:serviceaccount:flux-system:publish-network apply --server-side --dry-run=server -f outside.yaml 2>outside.log; then
              exit 1
            fi
            grep -F 'Virtualization delivery outside the designated namespace' outside.log
        """)
    with subtest("Network-only adoption with the legacy KubeVirt writer"):
        run(worker + "--network")
        machine.fail(shell + worker + "--network")
        run("ks get addon/kubevirt-operator addon/kubevirt-cr")
        run(f"""
            test ! -e {manifests}/flux-network-roots.yaml.skip
            test -f {manifests}/flux-compute-roots.yaml.skip
            found=$(k get validatingadmissionpolicy/hold-multus validatingadmissionpolicybinding/hold-multus --ignore-not-found -o name)
            test -z "$found"
            for dir in kubevirt-operator kubevirt; do
                k --as=system:serviceaccount:flux-system:publish-kubevirt apply --server-side --force-conflicts --dry-run=server \
                    -k kubernetes/clusters/erebonia/$dir
            done
        """)
        if network_only:
            with subtest("Adopt the live health grant and restrict list access to kubevirt"):
                run("""
                    sa=system:serviceaccount:flux-system:publish-kubevirt
                    k -n kubevirt create role flux-kubevirt-health --verb=list --resource=replicasets.apps,pods
                    k -n kubevirt create rolebinding flux-kubevirt-health --role=flux-kubevirt-health --serviceaccount=flux-system:publish-kubevirt
                    yq 'select(.kind == "Role" or .kind == "RoleBinding")' kubernetes/infrastructure/erebonia/compute-roots.yaml |
                      k apply --server-side --force-conflicts -f -
                    for resource in replicasets.apps pods; do
                      k --as="$sa" -n kubevirt get "$resource" -o name
                      test "$(k --as="$sa" auth can-i list "$resource" -n default || true)" = no
                    done
                    test "$(k --as="$sa" auth can-i list secrets -n kubevirt || true)" = no
                """)
        else:
            guest()
    if not network_only:
        with subtest("Operator and CR in order, new guest on Flux networking"):
            run(worker + "--apply")
            machine.fail(shell + worker + "--apply")
            platform()
            assert original == run("k -n kubevirt get kubevirts.kubevirt.io/kubevirt -o jsonpath='{.metadata.uid}'")
            owners()
            guest()
        if worker_only:
            with subtest("Transfer a running worker, then replace the instance"):
                worker_handoff()
        with subtest("Boot the first compatible system and recheck the guest"):
            machine.shutdown()
            machine.start()
            machine.wait_for_unit("k3s.service")
            platform()
            owners()
            if worker_only:
                wait("flux wait --for=condition=Ready kustomization/infrastructure kustomization/ci-workloads kustomization/woodpecker-worker --timeout=10s")
                run("""
                    for name in flux-platform flux-virtualization flux-network-roots flux-compute-roots flux-woodpecker-worker-root; do
                        test ! -L "/var/lib/rancher/k3s/server/manifests/$name.yaml"
                        test -z "$(ks get addon/$name --ignore-not-found -o name)"
                    done
                    sa=system:serviceaccount:flux-system:publish-kubevirt
                    k --as="$sa" -n kubevirt get pods -o name
                    test "$(k --as="$sa" auth can-i list pods -n default || true)" = no
                """)
                wait("k -n woodpecker-ci-workers wait --for=condition=Ready vmi/woodpecker-ci-worker --timeout=10s")
            guest()
except Exception:
    print(machine.execute(shell.replace("set -eo pipefail", "") + """
        systemctl --failed
        k get nodes,pods -A
        k get kustomization,gitrepository,helmrepository,helmrelease,helmcharts.source.toolkit.fluxcd.io -A
        k get kubevirt,vmi -A
        k get events -A --sort-by=.lastTimestamp | tail -30
        k -n kubevirt logs deploy/virt-operator --tail=25
        df -h
    """))
    raise
