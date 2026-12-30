# The NixOS driver provides machine and subtest.
# ruff: noqa: F821
from datetime import timedelta

flux = "k3s kubectl -n flux-system "
root = "kustomization.kustomize.toolkit.fluxcd.io/"
old = "/var/lib/rancher/k3s/server/manifests/flux-ci-inputs.yaml"
retire = "bash /etc/proof/retire.sh "
machine.wait_for_unit("k3s.service")
legacy = machine.succeed("readlink -f /run/current-system").strip()
revision = machine.succeed("cat /etc/proof/revision").strip()
digest = machine.succeed("jq -er '.manifests[0].digest' /etc/proof/index.json").strip()


def check(origin: str) -> list[str]:
    git = origin == "git"
    selected = revision if git else digest
    kind = "GitRepository" if git else "OCIRepository"
    ids = []
    for name in ["infrastructure", "ci-workloads", "pilot"]:
        source = "ci-" + revision if git and name == "pilot" else "nixos"
        command = flux + "get " + root + name + " -o json"
        machine.wait_until_succeeds(
            command + " | jq -e '"
            f'.spec.sourceRef.kind == "{kind}" and .spec.sourceRef.name == "{source}" and '
            '.status.observedGeneration == .metadata.generation and '
            f'(.status.lastAppliedRevision // "" | endswith("{selected}")) and '
            'any(.status.conditions[]; .type == "Ready" and .status == "True")\'',
            timeout=timedelta(minutes=6),
        )
        ids.append(machine.succeed(command + " | jq -er .metadata.uid").strip())
    machine.succeed(flux + f"get cm/proof -o json | jq -e '.data.origin == \"{origin}\"'")
    if git:
        machine.succeed(
            retire + "--check",
            f"test -L {old}",
            "k3s kubectl -n kube-system get addon/flux-ci-inputs",
            flux + f"get cm/ci-selection -o json | jq -e '.data.ciSource == \"ci-{revision}\"'",
        )
    else:
        machine.succeed(f"test ! -L {old} && test ! -e {old}", retire + "--retire")
    return ids


with subtest("legacy AddOn selects a commit-pinned Git child"):
    roots = check("git")

with subtest("activate OCI with production cleanup"):
    machine.succeed(legacy + "/specialisation/oci/bin/switch-to-configuration test")
    assert check("oci") == roots
    machine.succeed("sha256sum /run/static-oci/*.crt > /run/identities.sha256")

with subtest("rollback recreates the publisher link and restores Git selection"):
    machine.succeed(legacy + "/bin/switch-to-configuration test")
    assert check("git") == roots

with subtest("reactivation reuses identities and retires the restored link"):
    machine.succeed(legacy + "/specialisation/oci/bin/switch-to-configuration test")
    assert check("oci") == roots
    machine.succeed("sha256sum --check /run/identities.sha256")

with subtest("reject unexpected entries and tolerate collected publisher outputs"):
    machine.succeed("systemctl stop k3s", f"touch {old}")
    machine.fail(retire + "--retire")
    machine.succeed(f"test -f {old}", f"rm {old}", f"ln -s /etc/os-release {old}")
    machine.fail(retire + "--check")
    machine.fail(retire + "--retire")
    machine.succeed(f"test -L {old}", f"ln -sfn /missing {old}")
    machine.fail(retire + "--retire")
    machine.succeed(
        f"test -L {old}",
        f"ln -sfn /nix/store/{'0' * 32}-ci-inputs.json {old}",
        retire + "--retire",
        f"test ! -L {old}",
    )

with subtest("fail closed on incomplete PKI"):
    machine.succeed("systemctl stop static-oci-pki", "unlink /run/static-oci/runtime.key")
    machine.fail("systemctl start static-oci-pki")
    machine.succeed("systemctl is-failed static-oci-pki")
