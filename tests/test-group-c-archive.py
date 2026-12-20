#!/usr/bin/env python3
"""Real ZIP, hashing and permission tests using disposable fixtures only."""
import importlib.util
import json
import os
import stat
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("archive", Path(__file__).resolve().parents[1] / "lib/group-c-archive.py")
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)


def fixture(path, changes=None, extra=()):
    p = {"name": "fixture/package", "version": "1.0.0", "source": {"reference": "test"}}
    files = {
        "index.php": "<?php echo 'fixture';", "bin/console": "<?php // fixture",
        "composer.json": json.dumps({"name": "mautic/mautic", "extra": {"public-dir": "."}}),
        "composer.lock": json.dumps({"packages": [p]}),
        "app/release_metadata.json": json.dumps({"version": "7.2.4", "minimum_php_version": "8.2.0", "maximum_php_version": "8.5.99"}),
        "app/console-application.php": "<?php // fixture",
        "vendor/autoload.php": "<?php // fixture",
        "vendor/composer/installed.json": json.dumps({"packages": [p], "dev": False}),
        "plugins/GrapesJsBuilderBundle/Assets/library/js/dist/main.js": "// fixture",
        "./config/.gitkeep": "", "media/images/.htaccess": "# fixture", "media/files/.htaccess": "# fixture",
        "var/logs/": "", "var/cache/": "", "var/tmp/": "",
    }
    for key, value in (changes or {}).items():
        if value is None:
            files.pop(key, None)
        else:
            files[key] = value
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", UserWarning)
        with zipfile.ZipFile(path, "w") as z:
            for k, v in files.items():
                z.writestr(k, v)
            for k, v in extra:
                z.writestr(k, v)


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="mautic-archive-", dir="/root")
        self.addCleanup(self.temp.cleanup)
        self.t = Path(self.temp.name)
        self.root = self.t / "tree"
        self.root.mkdir(mode=0o755)
        self.zip = self.t / "fixture.zip"

    def extract(self, changes=None, extra=(), version="7.2.4-security.1", php="8.5.0"):
        fixture(self.zip, changes, extra)
        a.extract(self.zip, self.root, version, php)

    def prepare(self):
        self.extract()
        a.prepare(self.root, 987, 987)

    def test_valid(self):
        self.extract()
        self.assertTrue((self.root / "index.php").is_file())

    def test_wrong_version(self):
        with self.assertRaises(ValueError):
            self.extract(version="7.2.5")

    def test_unsupported_php(self):
        with self.assertRaises(ValueError):
            self.extract(php="8.6.0")

    def test_missing_vendor(self):
        with self.assertRaises(OSError):
            self.extract({"vendor/autoload.php": None})

    def test_missing_assets(self):
        with self.assertRaises(ValueError):
            self.extract({"plugins/GrapesJsBuilderBundle/Assets/library/js/dist/main.js": None})

    def test_bad_lock(self):
        with self.assertRaises(ValueError):
            self.extract({"composer.lock": json.dumps({"packages": [{"name": "fixture/package", "version": "2.0"}]})})

    def test_dev(self):
        with self.assertRaises(ValueError):
            self.extract({"vendor/composer/installed.json": json.dumps({"packages": [{"name": "fixture/package", "version": "1.0.0", "source": {"reference": "test"}}], "dev": True})})

    def test_audit_override(self):
        with self.assertRaises(ValueError):
            self.extract({"composer.json": json.dumps({"name": "mautic/mautic", "config": {"audit": {"ignore": ["test"]}}})})

    def test_traversal(self):
        with self.assertRaises(ValueError):
            self.extract(extra=[("../escape", "bad")])
        self.assertFalse((self.t / "escape").exists())

    def test_absolute(self):
        with self.assertRaises(ValueError):
            self.extract(extra=[("/absolute", "bad")])

    def test_duplicate(self):
        with self.assertRaises(ValueError):
            self.extract(extra=[("./index.php", "bad")])

    def test_symlink(self):
        link = zipfile.ZipInfo("symlink")
        link.create_system = 3
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        with self.assertRaises(ValueError):
            self.extract(extra=[(link, "../escape")])

    def test_special_file(self):
        item = zipfile.ZipInfo("fifo")
        item.create_system = 3
        item.external_attr = (stat.S_IFIFO | 0o644) << 16
        with self.assertRaises(ValueError):
            self.extract(extra=[(item, "")])

    def test_preconfigured(self):
        with self.assertRaises(ValueError):
            self.extract(extra=[("config/local.php", "<?php // not a clean release")])

    def test_config_package_override(self):
        with self.assertRaises(ValueError):
            self.extract(extra=[("config/packages/custom.yaml", "fixture")])

    def test_manifest(self):
        self.extract()
        m = self.t / "manifest.json"
        m.write_text(json.dumps(a.manifest(self.root)))
        a.verify_manifest(self.root, m)
        # Approved later plugin additions may be root-owned; old files must remain unchanged.
        (self.root / "extra.txt").write_text("new")
        a.verify_manifest(self.root, m)
        (self.root / "index.php").write_text("changed")
        with self.assertRaises(ValueError):
            a.verify_manifest(self.root, m)

    def test_writable_code(self):
        self.extract()
        (self.root / "index.php").chmod(0o666)
        with self.assertRaises(ValueError):
            a.manifest(self.root)

    def test_live_code_link(self):
        self.extract()
        (self.root / "link").symlink_to("/etc/passwd")
        with self.assertRaises(ValueError):
            a.manifest(self.root)

    def test_runtime_seal(self):
        self.prepare()
        a.check_runtime(self.root, 987, 987, False)
        p = self.root / "config/local.php"
        p.write_text("<?php // fixture")
        os.chown(p, 987, 987)
        p.chmod(0o600)
        a.seal(self.root, 987, 987)
        a.check_runtime(self.root, 987, 987, True)
        a.seal(self.root, 987, 987)
        self.assertEqual(p.stat().st_uid, 0)
        self.assertEqual(stat.S_IMODE(p.stat().st_mode), 0o640)

    def test_runtime_drift(self):
        self.prepare()
        (self.root / "var").chmod(0o755)
        with self.assertRaises(ValueError):
            a.check_runtime(self.root, 987, 987, False)

    def test_seal_refuses_extra(self):
        self.prepare()
        p = self.root / "config/local.php"
        p.write_text("<?php // fixture")
        os.chown(p, 987, 987)
        (self.root / "config/unexpected.php").write_text("<?php // fixture")
        with self.assertRaises(ValueError):
            a.seal(self.root, 987, 987)

    def test_seal_refuses_link(self):
        self.prepare()
        (self.root / "config/local.php").symlink_to("/etc/passwd")
        with self.assertRaises(ValueError):
            a.seal(self.root, 987, 987)


if __name__ == "__main__":
    unittest.main(verbosity=1)
