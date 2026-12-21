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


def read_message(stream):
    raw = stream.read(2_000_001)
    if len(raw) > 2_000_000:
        raise ValueError('Input too large')
    fields = raw.decode('utf-8').splitlines()
    if len(fields) != 9 or any(not field for field in fields):
        raise ValueError('Invalid fields')
    username, password, host, port, security, sender, recipient, instance, encoded = fields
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
    cms = base64.b64decode(encoded, validate=True)
    if not 32 <= len(cms) <= 500_000:
        raise ValueError('Invalid attachment size')
    message = email.message.EmailMessage()
    message['From'] = sender
    message['To'] = recipient
    message['Subject'] = 'Mautic installation credentials (S/MIME encrypted)'
    message.set_content(cms, maintype='application', subtype='pkcs7-mime',
                        cte='base64', params={'smime-type': 'enveloped-data', 'name': 'credentials.p7m'},
                        disposition='attachment', filename='credentials.p7m')
    return username, password, host, int(port), security, sender, recipient, message


def send_message(data):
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
        if client.send_message(message, from_addr=sender, to_addrs=[recipient]):
            raise RuntimeError('Recipient refused')


if __name__ == '__main__':
    try:
        send_message(read_message(sys.stdin.buffer))
    except Exception:
        print('Encrypted SMTP notification failed or outcome is ambiguous; manual review required.', file=sys.stderr)
        sys.exit(1)
