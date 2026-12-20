#!/usr/bin/env python3
"""Convert seven newline-separated private fields into one JSON record on stdout."""
import base64
import json
import re
import sys

fields = sys.stdin.buffer.read(2_000_000 + 1)
if len(fields) > 2_000_000:
    raise SystemExit(2)
try:
    data = fields.decode('ascii').splitlines()
    if len(data) != 7:
        raise ValueError('Incorrect field count')
    access, secret, region, sender, recipient, instance, cms_b64 = data
    email_rx = r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}'
    if not all(re.fullmatch(email_rx, a) for a in (sender, recipient)):
        raise ValueError('Invalid email')
    if not re.fullmatch(r'[a-z][a-z0-9-]{0,31}', instance):
        raise ValueError('Invalid instance')
    if not re.fullmatch(r'[a-z]{2}(?:-[a-z0-9]+)+-[0-9]+', region):
        raise ValueError('Invalid region')
    if not access or not secret or '\x00' in access + secret:
        raise ValueError('Invalid credentials')
    ciphertext = base64.b64decode(cms_b64, validate=True)
    if not (32 <= len(ciphertext) <= 500_000):
        raise ValueError('Invalid ciphertext size')
    json.dump({'access': access, 'secret': secret, 'region': region,
               'from': sender, 'to': recipient, 'instance': instance,
               'cms': cms_b64}, sys.stdout, separators=(',', ':'))
except (UnicodeError, ValueError, TypeError):
    # Do not echo raw input or secrets on failure.
    raise SystemExit(2)
