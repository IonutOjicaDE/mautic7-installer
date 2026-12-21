#!/usr/bin/env python3
import importlib.util
import io
from pathlib import Path
import tarfile
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("restore_extract", Path(__file__).resolve().parents[1] / "lib/restore-extract.py")
restore = importlib.util.module_from_spec(spec)
spec.loader.exec_module(restore)


class ExtractionTests(unittest.TestCase):
    def archive(self, root, extra=()):
        archive = root / "app.tar.gz"
        with tarfile.open(archive, "w:gz") as tar:
            for name in ("config/local.php", "bin/console", "vendor/autoload.php"):
                item = tarfile.TarInfo(name)
                item.size = 1
                tar.addfile(item, io.BytesIO(b"x"))
            for name, kind in extra:
                item = tarfile.TarInfo(name)
                item.type = kind
                item.linkname = "/etc/passwd"
                tar.addfile(item)
        return archive

    def test_extracts_regular_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dest = root / "out"
            dest.mkdir()
            restore.extract(self.archive(root), dest)
            self.assertEqual((dest / "config/local.php").read_bytes(), b"x")

    def test_rejects_unsafe_members(self):
        for name, kind in (("../escape", tarfile.REGTYPE), ("/absolute", tarfile.REGTYPE),
                           ("bin/console", tarfile.REGTYPE), ("link", tarfile.SYMTYPE),
                           ("hard", tarfile.LNKTYPE), ("fifo", tarfile.FIFOTYPE),
                           ("bad\nname", tarfile.REGTYPE), ("var/queue/email/message", tarfile.REGTYPE)):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                dest = root / "out"
                dest.mkdir()
                with self.assertRaises((ValueError, OSError)):
                    restore.extract(self.archive(root, [(name, kind)]), dest)

    def test_refuses_nonempty_destination(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dest = root / "out"
            dest.mkdir()
            (dest / "existing").touch()
            with self.assertRaises(ValueError):
                restore.extract(self.archive(root), dest)


if __name__ == "__main__":
    unittest.main()
