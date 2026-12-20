#!/usr/bin/env python3
"""Purely local pinned plugin registry validation, safe extraction and manifest checks."""
import hashlib
import io
import json
import os
from pathlib import Path
import re
import stat
import sys
import tarfile

ALLOWED = {"filesystem-queue": ("wieslawgolec/plugin-filesystem-queue", "FileSystemQueueBundle"),
           "amazon-ses": ("pm-pmaas/etailors_amazon_ses", "AmazonSesBundle")}


def fail(message):
    raise SystemExit("Plugin registry/artifact error: " + message)


def load_registry(path):
    registry = json.loads(Path(path).read_text(encoding="utf-8"))
    if registry.get("schema") != 1 or len(registry.get("plugins", [])) != 2:
        fail("unsupported registry schema")
    entries = {}
    for plugin in registry["plugins"]:
        identifier = plugin.get("id")
        if identifier in entries or identifier not in ALLOWED:
            fail("unknown or duplicate plugin")
        if (plugin.get("repository"), plugin.get("directory")) != ALLOWED[identifier]:
            fail("plugin identity mismatch")
        if plugin.get("enabled") is not True or not re.fullmatch(r"[a-f0-9]{40}", plugin.get("commit", "")):
            fail("enabled pinned commit required")
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", plugin.get("bundle_version", "")):
            fail("invalid bundle version")
        entries[identifier] = plugin
    return entries


def files(root):
    root = Path(root)
    if not root.is_dir() or root.is_symlink():
        fail("plugin directory missing or symlink")
    found = {}
    for base, directories, filenames in os.walk(root, followlinks=False):
        for name in directories + filenames:
            path = Path(base) / name
            st = os.lstat(path)
            if stat.S_ISLNK(st.st_mode) or not (stat.S_ISDIR(st.st_mode) or stat.S_ISREG(st.st_mode)):
                fail("unsafe plugin entry")
            if st.st_uid != 0 or st.st_mode & 0o022:
                fail("plugin is not root-owned and non-writable")
            if stat.S_ISREG(st.st_mode):
                if st.st_nlink != 1 or (st.st_mode & 0o777) != 0o644:
                    fail("unexpected plugin file mode or hardlink")
                rel = path.relative_to(root).as_posix()
                found[rel] = hashlib.sha256(path.read_bytes()).hexdigest()
            elif (st.st_mode & 0o777) != 0o755:
                fail("unexpected plugin directory mode")
    if not found or "composer.json" not in found:
        fail("incomplete plugin")
    return found


def extract(destination):
    dest = Path(destination)
    if not dest.is_dir() or any(dest.iterdir()):
        fail("extraction destination must be empty")
    total = 0
    count = 0
    with tarfile.open(fileobj=sys.stdin.buffer, mode="r|*") as archive:
        for member in archive:
            count += 1
            if count > 2000:
                fail("too many entries")
            name = member.name.rstrip("/") if member.isdir() else member.name
            parts = name.split("/")
            if (not name or name.startswith("/") or any(p in ("", ".", "..") for p in parts)
                    or "\\" in name or len(name) > 400):
                fail("unsafe archive name")
            target = dest.joinpath(*parts)
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
                target.chmod(0o755)
            elif member.isfile():
                if member.size < 0 or member.size > 25_000_000:
                    fail("oversized plugin entry")
                total += member.size
                if total > 100_000_000:
                    fail("plugin exceeds extraction budget")
                target.parent.mkdir(parents=True, exist_ok=True)
                if target.exists():
                    fail("duplicate plugin entry")
                data = archive.extractfile(member)
                if data is None:
                    fail("unreadable archive member")
                with target.open("xb") as output:
                    output.write(data.read())
                target.chmod(0o644)
            else:
                fail("archive includes symlink, hardlink or special entry")
    if not (dest / "composer.json").is_file():
        fail("missing composer.json")
    files(dest)


def main():
    command, *args = sys.argv[1:]
    if command == "registry" and len(args) == 1:
        plugins = load_registry(args[0])
        for identifier in ("filesystem-queue", "amazon-ses"):
            plugin = plugins[identifier]
            print("|".join([identifier, plugin["repository"], plugin["commit"], plugin["directory"], plugin["bundle_version"]]))
    elif command == "extract" and len(args) == 1:
        extract(args[0])
    elif command == "digest" and len(args) == 1:
        digest = hashlib.sha256(json.dumps(files(args[0]),sort_keys=True,separators=(",", ":")).encode()).hexdigest()
        print(digest)
    else:
        fail("usage: registry REGISTRY | extract DIRECTORY | digest DIRECTORY")


if __name__ == "__main__":
    main()
