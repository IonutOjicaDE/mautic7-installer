#!/usr/bin/env python3
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("backup_catalog", Path(__file__).resolve().parents[1] / "lib/backup-catalog.py")
catalog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)


class CatalogTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        # Ownership/mode checks are exercised on the target Linux host.
        self.permissions = patch.object(catalog, "private")
        self.permissions.start()
        self.addCleanup(self.permissions.stop)
        self.counts = dict(zip(catalog.KEYS, (3, 2, 2, 1)))

    def backup(self, name):
        d = self.root / name
        d.mkdir()
        for file in catalog.DATA:
            (d / file).write_text(file)
        catalog.seal(d, "demo", name)
        return d

    def test_calendar_retention(self):
        names = [f"2026{month:02d}{day:02d}T020000Z-1"
                 for month in range(1, 13) for day in (1, 8, 15, 22, 28)]
        keep = catalog.retained(names, self.counts)
        self.assertEqual(len(keep), 8)
        self.assertIn("20261228T020000Z-1", keep)
        self.assertIn("20261222T020000Z-1", keep)
        self.assertTrue(any(n.startswith("202606") for n in keep))

    def test_policy_rejects_invalid_values(self):
        p = self.root / "policy"
        p.write_text("DAILY=3\nWEEKLY=2\nMONTHLY=2\nHALF_YEARLY=1\n")
        self.assertEqual(catalog.policy(p), self.counts)
        p.write_text("DAILY=0\nWEEKLY=0\nMONTHLY=0\nHALF_YEARLY=0\n")
        with self.assertRaises(ValueError):
            catalog.policy(p)

    def test_integrity_and_instance(self):
        name = "20261220T020000Z-1"
        d = self.backup(name)
        catalog.verify(d, "demo", name)
        with self.assertRaises(ValueError):
            catalog.verify(d, "other", name)
        (d / "database.sql.gz").write_text("corrupted")
        with self.assertRaises(ValueError):
            catalog.verify(d, "demo", name)

    def test_prune_preserves_legacy_and_aborts_on_corruption(self):
        old = self.backup("20260101T020000Z-1")
        new = self.backup("20261220T020000Z-1")
        legacy = self.root / "20251201T020000Z-1"
        legacy.mkdir()
        (new / "database.sql.gz").write_text("corrupted")
        with self.assertRaises(ValueError):
            catalog.prune(self.root, "demo", dict(zip(catalog.KEYS, (1, 0, 0, 0))))
        self.assertTrue(old.exists())
        self.assertTrue(legacy.exists())

    def test_v2_remains_verifiable(self):
        name = "20260101T020000Z-1"
        d = self.root / name
        d.mkdir()
        for file in catalog.V2_DATA:
            (d / file).write_text(file)
        (d / "backup.meta").write_text(catalog.json.dumps({"schema": 2, "instance": "demo", "name": name}))
        files = (*catalog.V2_DATA, "backup.meta")
        (d / "SHA256SUMS").write_text("".join(f"{catalog.checksum(d / f)}  {f}\n" for f in files))
        catalog.verify(d, "demo", name)

    def test_prune_only_expired_complete_sets(self):
        old = self.backup("20260101T020000Z-1")
        new = self.backup("20261220T020000Z-1")
        legacy = self.root / "20251201T020000Z-1"
        legacy.mkdir()
        catalog.prune(self.root, "demo", dict(zip(catalog.KEYS, (1, 0, 0, 0))))
        self.assertFalse(old.exists())
        self.assertTrue(new.exists())
        self.assertTrue(legacy.exists())


@unittest.skipUnless(os.name == "posix" and os.geteuid() == 0, "requires root on Linux")
class PermissionTests(unittest.TestCase):
    def test_private_paths_reject_links_and_modes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            root.chmod(0o700)
            file = root / "file"
            file.write_text("data")
            file.chmod(0o600)
            catalog.private(root, True)
            catalog.private(file)
            link = root / "link"
            link.symlink_to(file)
            with self.assertRaises(ValueError):
                catalog.private(link)
            link.unlink()
            os.link(file, link)
            with self.assertRaises(ValueError):
                catalog.private(file)
            link.unlink()
            file.chmod(0o644)
            with self.assertRaises(ValueError):
                catalog.private(file)


if __name__ == "__main__":
    unittest.main()
