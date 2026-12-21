#!/usr/bin/env python3
"""Offline tests for extensible plugin registry validation and review."""
import copy
import importlib.util
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("plugin_registry", ROOT / "lib/group-d-plugin.py")
registry = importlib.util.module_from_spec(spec)
spec.loader.exec_module(registry)


def plugin(identifier, directory, **extra):
    return dict(id=identifier, directory=directory, repository="example/" + identifier,
                commit="a" * 40, bundle_version="1.2.3", enabled=True,
                depends_on=[], mautic_majors=[], **extra)


class RegistryTests(unittest.TestCase):
    def setUp(self):
        self.data = {"schema": 2, "plugins": [
            plugin("filesystem-queue", "FileSystemQueueBundle"),
            plugin("example", "ExampleBundle"),
            plugin("amazon-ses", "AmazonSesBundle"),
        ]}

    def test_add_and_order_dependencies(self):
        self.data["plugins"][0]["depends_on"] = ["example"]
        selected = registry.validate_registry(self.data, require_ses=True, mautic_version="7.0.0")
        self.assertEqual([p["id"] for p in selected], ["example", "filesystem-queue", "amazon-ses"])
        self.data["plugins"][1]["enabled"] = False
        with self.assertRaisesRegex(registry.RegistryError, "disabled dependency"):
            registry.validate_registry(self.data)

    def test_cycles_and_required_plugins(self):
        self.data["plugins"][0]["depends_on"] = ["example"]
        self.data["plugins"][1]["depends_on"] = ["filesystem-queue"]
        with self.assertRaisesRegex(registry.RegistryError, "cycle"):
            registry.validate_registry(self.data)
        self.data["plugins"][1]["depends_on"] = []
        self.data["plugins"][2]["enabled"] = False
        registry.validate_registry(self.data)
        with self.assertRaisesRegex(registry.RegistryError, "amazon-ses"):
            registry.validate_registry(self.data, require_ses=True)
        self.data["plugins"][0]["enabled"] = False
        with self.assertRaisesRegex(registry.RegistryError, "filesystem-queue"):
            registry.validate_registry(self.data)

    def test_rejects_unsafe_or_incompatible_values(self):
        for field, value in [("id", "../bad"), ("directory", "../BadBundle"),
                             ("repository", "https://evil.example/x"), ("commit", "main"),
                             ("bundle_version", "1x2x3"), ("mautic_majors", [6])]:
            with self.subTest(field=field):
                data = copy.deepcopy(self.data)
                data["plugins"][1][field] = value
                with self.assertRaises(registry.RegistryError):
                    registry.validate_registry(data, mautic_version="7.0.0")
        self.data["plugins"][1]["directory"] = "FileSystemQueueBundle"
        with self.assertRaisesRegex(registry.RegistryError, "duplicate"):
            registry.validate_registry(self.data)

    def test_interactive_correction_requires_confirmation(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "plugins.json"
            self.data["plugins"][1]["commit"] = "main"
            path.write_text(json.dumps(self.data), encoding="utf-8")
            original = path.read_bytes()
            with patch.object(registry.sys.stdin, "isatty", return_value=True), \
                    patch("builtins.input", side_effect=["", "", "b" * 40, "no"]):
                self.assertEqual(registry.review(path, False, "7.0.0", interactive=True), 1)
            self.assertEqual(path.read_bytes(), original)
            with patch.object(registry.sys.stdin, "isatty", return_value=True), \
                    patch("builtins.input", side_effect=["", "", "b" * 40, "yes"]):
                self.assertEqual(registry.review(path, False, "7.0.0", interactive=True), 0)
            self.assertEqual(json.loads(path.read_text())["plugins"][1]["commit"], "b" * 40)

    def test_bundle_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Config").mkdir()
            (root / "Config/config.php").write_text("<?php return ['version' => '1.2.3'];")
            (root / "composer.json").write_text("{}")
            registry.verify_bundle(root, "1.2.3")
            with self.assertRaises(SystemExit):
                registry.verify_bundle(root, "1.2.4")
            (root / "composer.json").write_text("[]")
            with self.assertRaises(SystemExit):
                registry.verify_bundle(root, "1.2.3")

    def test_source_checks_pin_and_metadata_without_execution(self):
        plugin = self.data["plugins"][1]
        def git(command, **kwargs):
            operation = command[command.index("-C") + 2:]
            if operation[0] == "rev-parse":
                return SimpleNamespace(stdout=plugin["commit"] + "\n")
            if operation == ["show", "FETCH_HEAD:Config/config.php"]:
                return SimpleNamespace(stdout="<?php return ['version' => '1.2.3'];")
            if operation == ["show", "FETCH_HEAD:composer.json"]:
                return SimpleNamespace(stdout="{}")
            return SimpleNamespace(stdout="")
        with patch.object(registry.subprocess, "run", side_effect=git):
            registry.source_check(plugin)
            plugin["bundle_version"] = "9.9.9"
            with self.assertRaisesRegex(registry.RegistryError, "source check failed"):
                registry.source_check(plugin)


if __name__ == "__main__":
    unittest.main()
