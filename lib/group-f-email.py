#!/usr/bin/env python3
"""Send the encrypted finalization attachment using authenticated TLS SMTP.

Read private fields from stdin. Never log SMTP replies or exception details.
"""
import base64
import email.message
import re
import smtplib
import ssl
import sys


def read_message(stream, backup_alert=False):
    raw = stream.read(2_000_001)
    if len(raw) > 2_000_000:
        raise ValueError('Input too large')
    fields = raw.decode('utf-8').splitlines()
    if len(fields) != (10 if backup_alert else 9) or any(not field for field in fields):
        raise ValueError('Invalid fields')
    username, password, host, port, security, sender, recipient, instance, *payload = fields
    if not re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?', host):
        raise ValueError('Invalid host')
    if not re.fullmatch(r'[1-9][0-9]{0,4}', port) or not 1 <= int(port) <= 65535:
        raise ValueError('Invalid port')
    if security not in ('starttls', 'tls'):
        raise ValueError('TLS required')
    address = r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}'
    if any(len(value) > 254 or not re.fullmatch(address, value) for value in (sender, recipient)):
        raise ValueError('Invalid address')
    if not re.fullmatch(r'[a-z][a-z0-9-]{0,31}', instance):
        raise ValueError('Invalid instance')
    message = email.message.EmailMessage()
    message['From'] = sender
    message['To'] = recipient
    if backup_alert:
        day, outcome = payload
        if outcome not in ('failed', 'missed'):
            raise ValueError('Invalid backup event')
        if day == 'initial' and outcome == 'failed':
            message['Subject'] = f'Mautic initial backup failed: {instance}'
            message.set_content(f'The initial backup for {instance} failed. Inspect the installer log.\n')
        elif re.fullmatch(r'\d{4}-\d{2}-\d{2}', day):
            message['Subject'] = f'Mautic backup {outcome}: {instance} ({day})'
            message.set_content(f'The scheduled 02:15 UTC backup for {instance} on {day} {outcome}.\n'
                                f'Inspect the systemd journal for mautic7-{instance}-backup.service.\n')
        else:
            raise ValueError('Invalid backup date')
    else:
        cms = base64.b64decode(payload[0], validate=True)
        if not 32 <= len(cms) <= 500_000:
            raise ValueError('Invalid attachment size')
        message['Subject'] = 'Mautic installation credentials (S/MIME encrypted)'
        message.set_content(cms, maintype='application', subtype='pkcs7-mime',
                            cte='base64', params={'smime-type': 'enveloped-data', 'name': 'credentials.p7m'},
                            disposition='attachment', filename='credentials.p7m')
    return username, password, host, int(port), security, sender, recipient, message


def send_message(data, before_submit=None):
    username, password, host, port, security, sender, recipient, message = data
    context = ssl.create_default_context()
    if security == 'tls':
        connection = smtplib.SMTP_SSL(host, port, timeout=60, context=context)
    else:
        connection = smtplib.SMTP(host, port, timeout=60)
    with connection as client:
        client.ehlo()
        if security == 'starttls':
            client.starttls(context=context)
            client.ehlo()
        client.login(username, password)
        if before_submit is not None:
            before_submit()
        if client.send_message(message, from_addr=sender, to_addrs=[recipient]):
            raise RuntimeError('Recipient refused')


if __name__ == '__main__':
    backup_alert = sys.argv[1:] == ['--backup-alert']
    submitted = False

    def mark_submission():
        global submitted
        submitted = True

    try:
        if sys.argv[1:] not in ([], ['--backup-alert']):
            raise ValueError('Invalid mode')
        send_message(read_message(sys.stdin.buffer, backup_alert=backup_alert), mark_submission)
    except Exception:
        if backup_alert and not submitted:
            print('Backup alert failed before SMTP submission.', file=sys.stderr)
            sys.exit(10)
        print('SMTP notification failed or outcome is ambiguous; manual review required.', file=sys.stderr)
        sys.exit(1)
