"""Regression cases for inputs that may render successfully but cross owners."""
import tempfile
import unittest
from pathlib import Path

import yaml
from kubernetes_ownership import claim, validate_inputs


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

    def test_ownership(self):
        owners = {}
        source = {"kind": "GitRepository", "apiVersion": "source.toolkit.fluxcd.io/v1",
                  "metadata": {"name": "nixos", "namespace": "flux-system"}}
        claim(owners, "bootstrap", source)
        claim(owners, "independent", source, "other")
        with self.assertRaisesRegex(AssertionError, "duplicate resource"):
            claim(owners, "child", dict(source, apiVersion="source.toolkit.fluxcd.io/v1beta2"), "flux-system")
        namespace = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "compute"}}
        claim(owners, "infrastructure", namespace)
        with self.assertRaisesRegex(AssertionError, "duplicate resource"):
            claim(owners, "operator", namespace, "other")


if __name__ == "__main__":
    unittest.main()
