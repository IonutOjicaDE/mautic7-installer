#!/usr/bin/env python3
"""Exercise the actual Group D PHP bridge and payload builder locally."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

LIB = Path(__file__).resolve().parents[1] / "lib"
PHP = shutil.which("php")


class PayloadTests(unittest.TestCase):
    def payload(self, mode, data=""):
        return subprocess.run(
            [sys.executable, "-B", str(LIB / "group-d-payload.py"), mode],
            input=data, text=True, capture_output=True, check=False,
        )

    def test_queue_and_ses_encoding(self):
        queue = self.payload("queue")
        self.assertEqual(queue.returncode, 0)
        self.assertEqual(json.loads(queue.stdout)["messenger_dsn_failed"],
                         "filesystem://default/failed")
        ses = self.payload("ses", "test/key\nsecret+value\neu-central-1\n12\n")
        self.assertEqual(ses.returncode, 0)
        dsn = json.loads(ses.stdout)["mailer_dsn"]
        self.assertIn("test%2Fkey:secret%2Bvalue@", dsn)
        self.assertIn("ratelimit=12", dsn)

    def test_sns_and_invalid_inputs(self):
        sns = self.payload("sns", "arn:aws:sns:eu-central-1:123456789012:test\n")
        self.assertEqual(sns.returncode, 0)
        self.assertEqual(len(json.loads(sns.stdout)["amazon_ses_sns_topic_arns"]), 1)
        for mode, data in [("sns", "invalid\n"), ("ses", "\nsecret\nregion\n12\n"),
                           ("ses", "key\nsecret\nregion\ninvalid\n"), ("bad", "")]:
            with self.subTest(mode=mode):
                result = self.payload(mode, data)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("secret", result.stdout + result.stderr)


@unittest.skipUnless(PHP, "PHP CLI unavailable")
class PhpBridgeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.config = Path(self.temp.name) / "local.php"
        self.config.write_text("<?php\n$parameters = ['existing' => 'private-fixture'];\n",
                               encoding="utf-8")

    def bridge(self, mode, data, path=None):
        return subprocess.run(
            [PHP, str(LIB / "group-d-config.php"), mode, str(path or self.config)],
            input=data, text=True, capture_output=True, check=False,
        )

    def test_render_preserves_parameters_and_inspect_is_idempotent(self):
        changes = json.dumps({"messenger_dsn_email": "filesystem://default/email",
                              "mailer_dsn": "fixture-secret"})
        before = self.bridge("inspect", changes)
        self.assertEqual(before.returncode, 10)
        self.assertNotIn("fixture-secret", before.stdout + before.stderr)
        rendered = self.bridge("render", changes)
        self.assertEqual(rendered.returncode, 0)
        self.assertIn("private-fixture", rendered.stdout)
        self.config.write_text(rendered.stdout, encoding="utf-8")
        after = self.bridge("inspect", changes)
        self.assertEqual(after.returncode, 0)
        self.assertEqual(after.stdout + after.stderr, "")

    def test_rejects_invalid_changes_without_disclosing_secrets(self):
        for data in ['{"unknown":"fixture-secret"}', '{"mailer_dsn":false}',
                     '{"mailer_dsn":', '{"amazon_ses_sns_topic_arns":[123]}']:
            with self.subTest(data=data):
                result = self.bridge("render", data)
                self.assertEqual(result.returncode, 2)
                self.assertNotIn("fixture-secret", result.stdout + result.stderr)
        missing = self.bridge("inspect", "{}", self.config.with_name("missing.php"))
        self.assertEqual(missing.returncode, 2)


if __name__ == "__main__":
    unittest.main()
