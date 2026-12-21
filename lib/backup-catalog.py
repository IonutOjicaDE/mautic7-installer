#!/usr/bin/env python3
"""Verify and retain complete local backup sets. Never prune legacy or invalid sets."""
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import sys

NAME = re.compile(r"\d{8}T\d{6}Z-[0-9]+")
INSTANCE = re.compile(r"[a-z][a-z0-9-]{0,31}")
DATA = ("database.sql.gz", "application.tar.gz", "installer.tar.gz")
V2_DATA = ("database.sql", "application.tar.gz", "installer.tar.gz")
KEYS = ("DAILY", "WEEKLY", "MONTHLY", "HALF_YEARLY")


def private(path, directory=False):
    s = path.lstat()
    kind = stat.S_ISDIR(s.st_mode) if directory else stat.S_ISREG(s.st_mode)
    if not kind or s.st_uid != 0 or stat.S_IMODE(s.st_mode) != (0o700 if directory else 0o600):
        raise ValueError(f"Unsafe backup path: {path}")
    if not directory and s.st_nlink != 1:
        raise ValueError(f"Hardlinked backup file: {path}")


def policy(path):
    private(path)
    values = {}
    for line in path.read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        if not sep or key not in KEYS or key in values or not re.fullmatch(r"[0-9]{1,3}", value):
            raise ValueError("Invalid retention policy")
        values[key] = int(value)
    if set(values) != set(KEYS) or not any(values.values()):
        raise ValueError("Retention requires all four counts and at least one copy")
    return values


def timestamp(name):
    if not NAME.fullmatch(name):
        raise ValueError("Invalid backup name")
    return dt.datetime.strptime(name.split("-")[0], "%Y%m%dT%H%M%SZ").replace(tzinfo=dt.timezone.utc)


def checksum(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def seal(directory, instance, name):
    timestamp(name)
    private(directory, True)
    for file in DATA:
        private(directory / file)
        if (directory / file).stat().st_size == 0:
            raise ValueError("Empty backup component")
    meta = {"schema": 3, "instance": instance, "name": name}
    (directory / "backup.meta").write_text(json.dumps(meta, sort_keys=True) + "\n")
    files = (*DATA, "backup.meta")
    (directory / "SHA256SUMS").write_text("".join(f"{checksum(directory / f)}  {f}\n" for f in files))


def verify(directory, instance, name):
    timestamp(name)
    private(directory, True)
    private(directory / "backup.meta")
    meta = json.loads((directory / "backup.meta").read_text())
    if meta == {"schema": 3, "instance": instance, "name": name}:
        data = DATA
    elif meta == {"schema": 2, "instance": instance, "name": name}:
        data = V2_DATA
    else:
        raise ValueError(f"Unexpected backup metadata: {directory}")
    files = (*data, "backup.meta", "SHA256SUMS")
    if {p.name for p in directory.iterdir()} != set(files):
        raise ValueError(f"Incomplete backup: {directory}")
    for file in files:
        private(directory / file)
        if (directory / file).stat().st_size == 0:
            raise ValueError(f"Empty backup component: {file}")
    expected = "".join(f"{checksum(directory / f)}  {f}\n" for f in (*data, "backup.meta"))
    if (directory / "SHA256SUMS").read_text() != expected:
        raise ValueError(f"Checksum mismatch: {directory}")


def period(date, tier):
    if tier == "DAILY":
        return date.date()
    if tier == "WEEKLY":
        return date.isocalendar()[:2]
    if tier == "MONTHLY":
        return date.year, date.month
    return date.year, (date.month - 1) // 6


def retained(names, counts):
    ordered = sorted(names, key=lambda n: (timestamp(n), int(n.split("-")[1])), reverse=True)
    keep = set()
    for tier in KEYS:
        # A coarser period already represented by a finer tier needs no extra copy.
        covered = {period(timestamp(n), tier) for n in keep}
        added = 0
        for name in ordered:
            p = period(timestamp(name), tier)
            if added >= counts[tier]:
                break
            if p not in covered:
                keep.add(name)
                covered.add(p)
                added += 1
    if ordered:
        keep.add(ordered[0])
    return keep


def prune(directory, instance, counts):
    private(directory, True)
    names = []
    for child in directory.iterdir():
        if not NAME.fullmatch(child.name):
            continue
        # Existing pre-v2 backups remain untouched.
        if not (child / "backup.meta").exists():
            print(f"Preserving legacy or incomplete backup: {child.name}", file=sys.stderr)
            continue
        verify(child, instance, child.name)
        names.append(child.name)
    keep = retained(names, counts)
    for name in sorted(set(names) - keep):
        shutil.rmtree(directory / name)
        print(f"Removed expired backup: {name}")


def main(args):
    if len(args) == 2 and args[0] == "policy":
        policy(Path(args[1]))
        return
    if len(args) < 3 or not INSTANCE.fullmatch(args[2]):
        raise ValueError("Usage: seal|verify DIR INSTANCE NAME or prune DIR INSTANCE POLICY")
    command, directory, instance, *rest = args
    directory = Path(directory)
    if len(rest) != 1:
        raise ValueError("Expected one name or policy path")
    if command == "seal":
        seal(directory, instance, rest[0])
    elif command == "verify":
        verify(directory, instance, rest[0])
    elif command == "prune":
        prune(directory, instance, policy(Path(rest[0])))
    else:
        raise ValueError("Unknown command")


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main(sys.argv[1:])
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"Backup catalog: {error}", file=sys.stderr)
        sys.exit(1)
