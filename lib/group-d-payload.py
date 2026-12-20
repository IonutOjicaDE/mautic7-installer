#!/usr/bin/env python3
"""Build Mautic configuration changes from newline-separated values on stdin."""
import json
import sys
from urllib.parse import quote

mode = sys.argv[1] if len(sys.argv) == 2 else ''
values = [] if mode == 'queue' else sys.stdin.read().splitlines()
if mode == 'queue':
    obj = {
        'messenger_dsn_email': 'filesystem://default/email',
        'messenger_dsn_hit': 'filesystem://default/hit',
        'messenger_dsn_failed': 'filesystem://default/failed'
    }
elif mode == 'ses' and len(values) == 4:
    access, secret, region, rate = values
    if not access or not secret or not region.isascii() or not rate.isdecimal():
        sys.exit(2)
    obj = {'mailer_dsn': 'mautic+ses+api://' + quote(access, safe='') + ':' +
           quote(secret, safe='') + '@default?region=' + quote(region, safe='') +
           '&ratelimit=' + rate + '&batchmultiplier=10&connect_timeout=5&timeout=60'}
elif mode == 'sns' and len(values) == 1:
    arn = values[0]
    if not arn.startswith('arn:aws:sns:') or len(arn) > 400:
        sys.exit(2)
    obj = {'amazon_ses_sns_topic_arns': [arn]}
else:
    sys.exit(2)
print(json.dumps(obj, separators=(',', ':')))
