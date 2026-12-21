#!/usr/bin/env python3
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("restore_inspect", Path(__file__).resolve().parents[1] / "lib/restore-inspect.py")
restore = importlib.util.module_from_spec(spec)
spec.loader.exec_module(restore)


class RestoreInspectionTests(unittest.TestCase):
    def test_selection_rejects_paths_and_noninteractive_default(self):
        names = ["20261220T020000Z-1", "20261219T020000Z-2"]
        self.assertEqual(restore.choose(names, names[0], False), names[0])
        with patch("builtins.input", return_value="2"):
            self.assertEqual(restore.choose(names, None, True), names[1])
        for requested in ("../other", "missing", None):
            with self.assertRaises(ValueError):
                restore.choose(names, requested, False)

    def test_available_excludes_symlinks_and_unversioned_sets(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            valid = root / "20261220T020000Z-1"
            valid.mkdir()
            (valid / "backup.meta").write_text("{}")
            (root / "20261219T020000Z-2").mkdir()
            self.assertEqual(restore.available(root), [valid.name])

    def test_database_probe_uses_read_only_query(self):
        result = subprocess.CompletedProcess([], 0, stdout="database\ndatabase account\n")
        with patch.object(restore.subprocess, "run", return_value=result) as run:
            self.assertEqual(restore.database_conflicts("demo"), ["database", "database account"])
        argv = run.call_args.args[0]
        self.assertEqual(argv[0], "mariadb")
        self.assertTrue(argv[-1].startswith("SELECT "))
        self.assertIn(restore.database_name("demo"), argv[-1])

    def test_database_unavailable_is_an_error(self):
        with patch.object(restore.subprocess, "run", side_effect=FileNotFoundError):
            with self.assertRaises(ValueError):
                restore.database_conflicts("demo")


if __name__ == "__main__":
    unittest.main()
