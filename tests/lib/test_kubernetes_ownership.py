"""Regression cases for inputs that may render successfully but cross owners."""
import contextlib
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml
from kubernetes_ownership import (
    check_host,
    check_secret,
    check_workload_secrets,
    claim,
    render,
    validate_inputs,
)


class Ownership(unittest.TestCase):
    def test_inputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp).resolve()
            package = tree / "workload"
            shared = tree / "shared"
            for path in (package, shared, tree / "sibling"):
                path.mkdir()
            config = package / "kustomization.yaml"
            config.write_text("resources: [../shared]")
            validate_inputs(package, shared)
            for bad in [
                {"resources": ["../sibling"]},
                {"resources": ["https://example.invalid/base"]},
                {"components": ["../sibling"]},
                {"patches": [{"path": "../sibling"}]},
                {"configMapGenerator": [{"files": ["file=../sibling"]}]},
                {"secretGenerator": [{"envs": ["../sibling"]}]},
            ]:
                config.write_text(yaml.safe_dump(bad))
                with self.subTest(bad=bad), self.assertRaises(AssertionError):
                    validate_inputs(package, shared)
            config.write_text("resources: [link]")
            (package / "link").symlink_to(shared)
            with self.assertRaisesRegex(AssertionError, "symlink"):
                validate_inputs(package, shared)

    def test_flux_transforms(self):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp).resolve()
            base = "hosts/example/kubernetes"

            def package(path, items):
                directory = tree / base / path
                directory.mkdir(parents=True, exist_ok=True)
                (directory / "kustomization.yaml").write_text("resources: [objects.yaml]")
                (directory / "objects.yaml").write_text(yaml.safe_dump_all(items))

            def root(name, path, **options):
                return {
                    "apiVersion": "kustomize.toolkit.fluxcd.io/v1", "kind": "Kustomization",
                    "metadata": {"name": name, "namespace": "flux-system"},
                    "spec": {"path": f"./{base}/{path}", **options},
                }

            bootstrap = tree / "bootstrap.yaml"
            bootstrap.write_text(yaml.safe_dump(root("infrastructure", "infrastructure")))
            # A Flux namePrefix on app would make both ConfigMaps prod-app.
            for name in ("app", "prod-app"):
                package(f"workloads/{name}", [{"apiVersion": "v1", "kind": "ConfigMap",
                                               "metadata": {"name": name}}])

            def check(**options):
                package("infrastructure", [
                    root("app", "workloads/app", targetNamespace="prod", **options),
                    root("prod-app", "workloads/prod-app", targetNamespace="prod"),
                ])
                check_host(tree, "example", [bootstrap])

            check(postBuild={"substituteFrom": [{"kind": "ConfigMap", "name": "ci-selection"}]})
            for field, value in {
                "namePrefix": "prod-", "nameSuffix": "-test", "components": ["../other"],
                "patches": [{"patch": "[]"}], "patchesStrategicMerge": ["{}"],
                "patchesJson6902": [], "images": [], "commonMetadata": {},
            }.items():
                with self.subTest(field=field), self.assertRaisesRegex(AssertionError, field):
                    check(**{field: value})

            package("infrastructure", [{"apiVersion": "v1", "kind": "Secret",
                                        "metadata": {"name": "sops-age", "namespace": "flux-system"}}])
            with self.assertRaisesRegex(AssertionError, "flux-sops-age.service"):
                check_host(tree, "example", [bootstrap])

    def test_workload_secrets(self):
        def recipient():
            identity = subprocess.check_output(["age-keygen", "-pq"], stderr=subprocess.DEVNULL)
            return subprocess.check_output(["age-keygen", "-y"], input=identity).decode().strip()

        with tempfile.TemporaryDirectory() as tmp, contextlib.chdir(tmp):
            tree = Path(tmp)
            package = tree / "hosts/example/kubernetes/workloads/agent"
            (package / "secrets").mkdir(parents=True)
            secret = package / "secrets/proof.sops.yaml"
            (package / "kustomization.yaml").write_text("resources: [secrets/proof.sops.yaml]")
            admin, cluster, host = recipient(), recipient(), recipient()
            rules = Path(".sops.yaml")
            rules.write_text(f"""keys:
  - &admin {admin}
  - &sv_example {host}
  - &flux_example {cluster}
creation_rules:
  - path_regex: ^hosts/example/kubernetes/(.*/)?secrets/.*
    encrypted_regex: ^(data|stringData)$
    key_groups:
      - age: [*admin, *flux_example]
""")
            encrypted = subprocess.check_output([
                "sops", "encrypt", "--filename-override", str(secret.relative_to(tree)),
                "--input-type", "yaml", "--output-type", "yaml", "/dev/stdin",
            ], input="""apiVersion: v1
kind: Secret
metadata: {name: proof}
data: {value: cHJvb2Y=}
stringData: {other: test}
""", text=True)
            secret.write_text(encrypted)

            def check():
                return check_workload_secrets(tree, "example", [package])

            recipients = check()
            check_secret(render(package)[0], recipients, package)
            secret.write_text("kind: Secret\ndata: [private-value")
            with self.assertRaises(AssertionError) as error:
                check()
            self.assertNotIn("private-value", str(error.exception))
            for field in ("data", "stringData"):
                item = yaml.safe_load(encrypted)
                item[field] = {"value": "plaintext"}
                secret.write_text(yaml.safe_dump(item))
                with self.assertRaisesRegex(AssertionError, "plaintext Secret"):
                    check()
            item = yaml.safe_load(encrypted)
            item["sops"]["pgp"] = [{"fp": "additional-provider"}]
            secret.write_text(yaml.safe_dump(item))
            with self.assertRaisesRegex(AssertionError, "age-only"):
                check()
            secret.write_text(encrypted.replace(cluster, host))
            with self.assertRaisesRegex(AssertionError, "unexpected recipients"):
                check()
            secret.write_text(encrypted)
            rules.write_text(rules.read_text().replace("*flux_example", "*sv_example"))
            with self.assertRaisesRegex(AssertionError, "unexpected recipients"):
                check()

    def test_ownership(self):
        owners = {}
        source = {"kind": "GitRepository", "apiVersion": "source.toolkit.fluxcd.io/v1",
                  "metadata": {"name": "nixos", "namespace": "flux-system"}}
        claim(owners, "bootstrap", source)
        claim(owners, "independent", source, "other")
        with self.assertRaisesRegex(AssertionError, "dynamic resource identity"):
            claim(owners, "child", source, "${namespace}")
        with self.assertRaisesRegex(AssertionError, "duplicate resource"):
            claim(owners, "child", dict(source, apiVersion="source.toolkit.fluxcd.io/v1beta2"), "flux-system")
        namespace = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "compute"}}
        claim(owners, "infrastructure", namespace)
        with self.assertRaisesRegex(AssertionError, "duplicate resource"):
            claim(owners, "operator", namespace, "other")


if __name__ == "__main__":
    unittest.main()
