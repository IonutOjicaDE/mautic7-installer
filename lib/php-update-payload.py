#!/usr/bin/env python3
"""Serialize the private SES input without passing credentials in argv."""
import json
import sys

values = sys.stdin.read().splitlines()
if len(values) < 6:
    sys.exit(2)
access, secret, region, sender, recipient, *body = values
print(json.dumps(dict(access=access, secret=secret, region=region, **{
    "from": sender, "to": recipient, "body": "\n".join(body)
})))
