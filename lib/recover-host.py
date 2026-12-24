#!/usr/bin/env python3
"""Read installer inputs from a verified local backup without extracting its system archive."""
import importlib.util
import json
from pathlib import Path
import re
import sys
import tarfile


spec = importlib.util.spec_from_file_location("backup_catalog", Path(__file__).with_name("backup-catalog.py"))
catalog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)

SECRETS = (
    "DB_PASSWORD", "MAUTIC_ADMIN_PASSWORD", "SES_ACCESS_KEY_ID",
    "SES_SECRET_ACCESS_KEY", "SNS_TOPIC_ARN", "SMTP_USERNAME", "SMTP_PASSWORD",
)
OPTIONAL_AWS_SECRETS = {"SES_ACCESS_KEY_ID", "SES_SECRET_ACCESS_KEY", "SNS_TOPIC_ARN"}


def verify(directory, instance):
    if not catalog.INSTANCE.fullmatch(instance):
        raise ValueError("Invalid source instance")
    catalog.verify(directory, instance, directory.name)


def candidates(root):
    catalog.private(root, True)
    damaged = False
    for path in sorted(root.iterdir(), reverse=True):
        if not catalog.NAME.fullmatch(path.name):
            continue
        try:
            catalog.private(path, True)
            meta = path / "backup.meta"
            catalog.private(meta)
            instance = json.loads(meta.read_text())["instance"]
            verify(path, instance)
            print(f"{instance} {path.name}")
        except (ValueError, TypeError, KeyError, OSError) as error:
            damaged = True
            print(f"Skipping {path.name}: {error}", file=sys.stderr)
    return 3 if damaged else 0


def inputs(directory, instance):
    base = f"etc/mautic-installer/instances/{instance}"
    paths = {f"{base}/{name}": name for name in ("backup-install.conf", "backup-retention.conf")}
    paths.update({f"{base}/secrets/{name}": name for name in SECRETS})
    paths[f"var/lib/mautic-installer/{instance}/d20-plugins-ready"] = "plugins"
    values = {}
    with tarfile.open(directory / "installer.tar.gz", "r|gz") as archive:
        for member in archive:
            key = paths.get(member.name.removeprefix("./"))
            if key is None:
                continue
            if (key in values or not member.isfile() or member.uid != 0
                    or member.mode & 0o7777 != 0o600 or not 0 <= member.size <= 65536):
                raise ValueError(f"Unsafe archived installer input: {key}")
            with archive.extractfile(member) as source:
                value = source.read()
            if b"\0" in value or b"\r" in value:
                raise ValueError(f"Invalid archived installer input: {key}")
            if not value and key not in OPTIONAL_AWS_SECRETS:
                raise ValueError(f"Empty archived installer input: {key}")
            if key in OPTIONAL_AWS_SECRETS and not re.fullmatch(rb"[^\x00-\x1f\x7f]{0,4096}\n?", value):
                raise ValueError(f"Unsafe archived secret: {key}")
            if key in SECRETS and key not in OPTIONAL_AWS_SECRETS and not re.fullmatch(rb"[ -~]{1,4096}\n?", value):
                raise ValueError(f"Invalid archived secret: {key}")
            values[key] = value.rstrip(b"\n") + b"\n"
    required = ("backup-install.conf", "backup-retention.conf", "plugins", "DB_PASSWORD", "MAUTIC_ADMIN_PASSWORD")
    for key in required:
        if key not in values:
            raise ValueError(f"Backup is missing {key}")
    for key in ("DB_PASSWORD", "MAUTIC_ADMIN_PASSWORD"):
        if not re.fullmatch(rb"[0-9a-f]{64}\n", values[key]):
            raise ValueError(f"Invalid archived secret: {key}")
    return values


def main(args):
    match args:
        case ["list", root]:
            return candidates(Path(root))
        case ["verify", path, instance]:
            verify(Path(path), instance)
        case ["input" | "optional-input" as operation, path, instance, name]:
            if not catalog.INSTANCE.fullmatch(instance):
                raise ValueError("Invalid source instance")
            values = inputs(Path(path), instance)
            if name not in values or (operation == "optional-input" and values[name] == b"\n"):
                if operation == "optional-input":
                    return 10
                raise ValueError(f"Backup is missing {name}")
            sys.stdout.buffer.write(values[name])
        case _:
            raise ValueError("Invalid recovery input request")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, TypeError, KeyError, tarfile.TarError) as error:
        print(f"Host recovery: {error}", file=sys.stderr)
        sys.exit(1)
