"""Regression cases for inputs that may render successfully but cross owners."""
import tempfile
import unittest
from pathlib import Path

import yaml
from kubernetes_ownership import check_host, claim, validate_inputs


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
