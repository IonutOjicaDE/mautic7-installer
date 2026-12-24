#!/usr/bin/env python3
"""Exercise finalization SMTP without network access or real credentials."""
import base64
import io
import pathlib
import runpy
import unittest
from unittest.mock import patch

module = runpy.run_path(str(pathlib.Path(__file__).resolve().parents[1] / 'lib/group-f-email.py'))
read_message = module['read_message']
send_message = module['send_message']


class SmtpTests(unittest.TestCase):
    def fields(self, **changes):
        fields = dict(username='test-user', password='test-password', host='smtp.example.com',
                      port='587', security='starttls', sender='sender@example.com',
                      recipient='recipient@example.com', instance='demo',
                      encoded=base64.b64encode(b'x' * 64).decode())
        fields.update(changes)
        return io.BytesIO(('\n'.join(fields.values()) + '\n').encode())

    def test_attachment_and_starttls(self):
        data = read_message(self.fields())
        self.assertEqual(data[-1].get_content_type(), 'application/pkcs7-mime')
        self.assertEqual(data[-1].get_filename(), 'credentials.p7m')
        with patch('smtplib.SMTP') as smtp:
            client = smtp.return_value.__enter__.return_value
            client.send_message.return_value = {}
            send_message(data)
            client.starttls.assert_called_once()
            client.login.assert_called_once_with('test-user', 'test-password')
            client.send_message.assert_called_once()

    def test_implicit_tls(self):
        with patch('smtplib.SMTP_SSL') as smtp:
            client = smtp.return_value.__enter__.return_value
            client.send_message.return_value = {}
            send_message(read_message(self.fields(port='465', security='tls')))
            smtp.assert_called_once()
            client.starttls.assert_not_called()

    def test_backup_alert_has_no_attachment_or_credentials(self):
        source = self.fields(encoded='2026-01-02\nmissed')
        data = read_message(source, backup_alert=True)
        message = data[-1]
        self.assertIn('missed', message['Subject'])
        self.assertEqual(list(message.iter_attachments()), [])
        self.assertNotIn('test-password', message.as_string())

    def test_tls_failure_never_authenticates(self):
        with patch('smtplib.SMTP') as smtp:
            client = smtp.return_value.__enter__.return_value
            client.starttls.side_effect = RuntimeError('TLS failure')
            with self.assertRaises(RuntimeError):
                send_message(read_message(self.fields()))
            client.login.assert_not_called()
            client.send_message.assert_not_called()

    def test_reject_invalid_fields(self):
        for changes in ({'security': 'plain'}, {'port': '65536'}, {'host': 'bad host'},
                        {'sender': 'a@example.com\nBcc: other@example.com'},
                        {'encoded': 'AA=='}, {'instance': '../bad'}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                read_message(self.fields(**changes))


if __name__ == '__main__':
    unittest.main()
