#!/usr/bin/env python3
"""Purely local pinned plugin registry validation, safe extraction and manifest checks."""
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tarfile
import tempfile

def fail(message):
    raise SystemExit("Plugin registry/artifact error: " + message)


class RegistryError(ValueError):
    def __init__(self, index, field, message):
        super().__init__(message)
        self.index, self.field = index, field


def validate_registry(registry, require_ses=False, mautic_version=None):
    if not isinstance(registry, dict) or registry.get("schema") != 2 or not isinstance(registry.get("plugins"), list):
        raise RegistryError(None, None, "expected schema 2 and a plugins array")
    entries = {}
    directories, repositories = set(), set()
    for index, plugin in enumerate(registry["plugins"]):
        def invalid(field, message):
            raise RegistryError(index, field, message)
        if not isinstance(plugin, dict):
            invalid(None, "plugin must be an object")
        identifier = plugin.get("id")
        if not isinstance(identifier, str) or not re.fullmatch(r"[a-z][a-z0-9-]{0,47}", identifier) or identifier in entries:
            invalid("id", "invalid or duplicate ID")
        directory, repository = plugin.get("directory"), plugin.get("repository")
        if not isinstance(directory, str) or not re.fullmatch(r"[A-Z][A-Za-z0-9]{0,79}Bundle", directory) or directory.lower() in directories:
            invalid("directory", "invalid or duplicate bundle directory")
        if not isinstance(repository, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9][A-Za-z0-9_.-]*", repository) or repository.lower() in repositories:
            invalid("repository", "expected a unique GitHub owner/repository")
        if not isinstance(plugin.get("enabled"), bool):
            invalid("enabled", "expected a boolean")
        if not isinstance(plugin.get("commit"), str) or not re.fullmatch(r"[a-f0-9]{40}", plugin["commit"]):
            invalid("commit", "expected a full lowercase Git commit SHA")
        if not isinstance(plugin.get("bundle_version"), str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", plugin["bundle_version"]):
            invalid("bundle_version", "expected a numeric x.y.z bundle version")
        depends = plugin.get("depends_on", [])
        if not isinstance(depends, list) or any(not isinstance(d, str) or not re.fullmatch(r"[a-z][a-z0-9-]{0,47}", d) for d in depends) or len(depends) != len(set(depends)):
            invalid("depends_on", "expected unique plugin IDs")
        majors = plugin.get("mautic_majors", [])
        if not isinstance(majors, list) or any(type(m) is not int or m < 1 for m in majors):
            invalid("mautic_majors", "expected a list of positive integers")
        if plugin["enabled"] and majors and mautic_version:
            major = str(mautic_version).split(".", 1)[0].lstrip("v")
            if not major.isdecimal() or int(major) not in majors:
                invalid("mautic_majors", "incompatible with selected Mautic major")
        entries[identifier] = plugin
        directories.add(directory.lower())
        repositories.add(repository.lower())
    for required in (["filesystem-queue", "amazon-ses"] if require_ses else ["filesystem-queue"]):
        if required not in entries or not entries[required]["enabled"]:
            raise RegistryError(None, None, "required plugin must be enabled: " + required)
    ordered, visiting, done = [], set(), set()
    def visit(identifier):
        index = registry["plugins"].index(entries[identifier])
        if identifier in visiting:
            raise RegistryError(index, "depends_on", "dependency cycle")
        if identifier in done:
            return
        visiting.add(identifier)
        for dependency in entries[identifier].get("depends_on", []):
            if dependency not in entries or not entries[dependency]["enabled"]:
                raise RegistryError(index, "depends_on", "missing or disabled dependency: " + dependency)
            visit(dependency)
        visiting.remove(identifier)
        done.add(identifier)
        ordered.append(entries[identifier])
    for identifier, plugin in entries.items():
        if plugin["enabled"]:
            visit(identifier)
    return ordered


def load_registry(path, require_ses=False, mautic_version=None):
    try:
        registry = json.loads(Path(path).read_text(encoding="utf-8"))
        return validate_registry(registry, require_ses, mautic_version)
    except (OSError, ValueError, TypeError) as error:
        fail(str(error))


def verify_metadata(config_text, version):
    pattern = r"""['"]version['"]\s*=>\s*['"]""" + re.escape(version) + r"""['"]"""
    if not re.search(pattern, config_text):
        fail("bundle version does not match Config/config.php")

def verify_bundle(directory, version):
    root = Path(directory)
    config = root / "Config/config.php"
    composer = root / "composer.json"
    if config.is_symlink() or composer.is_symlink() or not config.is_file() or not composer.is_file():
        fail("missing or unsafe bundle metadata")
    verify_metadata(config.read_text(encoding="utf-8"), version)
    if not isinstance(json.loads(composer.read_text(encoding="utf-8")), dict):
        fail("invalid composer.json")


def source_check(plugin):
    # Fetch only the declared GitHub repository and exact commit. Never execute it.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0")
    with tempfile.TemporaryDirectory() as directory:
        def git(*args):
            return subprocess.run(["git", "-c", "protocol.file.allow=never", "-c", "protocol.ext.allow=never",
                                   "-C", directory, *args], env=env, text=True, capture_output=True,
                                  check=True, timeout=180).stdout
        try:
            git("init", "-q")
            git("fetch", "--quiet", "--depth=1", "https://github.com/" + plugin["repository"] + ".git", plugin["commit"])
            if git("rev-parse", "FETCH_HEAD").strip() != plugin["commit"]:
                raise ValueError("commit identity mismatch")
            verify_metadata(git("show", "FETCH_HEAD:Config/config.php"), plugin["bundle_version"])
            if not isinstance(json.loads(git("show", "FETCH_HEAD:composer.json")), dict):
                raise ValueError("invalid composer.json")
        except (OSError, subprocess.SubprocessError, ValueError, SystemExit) as error:
            raise RegistryError(None, None, "source check failed for " + plugin["id"] + ": " + str(error)) from error


def review(path, require_ses, mautic_version, sources=False, interactive=False):
    path = Path(path)
    if path.is_symlink() or not path.is_file():
        fail("registry must be a regular file")
    while True:
        try:
            registry = json.loads(path.read_text(encoding="utf-8"))
            break
        except (OSError, ValueError) as error:
            print("Cannot read registry JSON: " + str(error), file=sys.stderr)
            if not interactive or not sys.stdin.isatty():
                return 1
            try:
                if input("Edit the file externally, then retry? [yes/no]: ").strip() != "yes":
                    return 1
            except (EOFError, KeyboardInterrupt):
                return 1
    changed = False
    while True:
        try:
            plugins = validate_registry(registry, require_ses, mautic_version)
            if sources:
                for plugin in plugins:
                    try:
                        source_check(plugin)
                    except RegistryError as error:
                        raise RegistryError(registry["plugins"].index(plugin), "commit", str(error)) from error
            break
        except RegistryError as error:
            print("Plugin registry: " + str(error), file=sys.stderr)
            if not interactive or not sys.stdin.isatty():
                return 1
            plugins = registry.get("plugins") if isinstance(registry, dict) else None
            if not isinstance(plugins, list) or not plugins:
                print("Correct the JSON structure manually.", file=sys.stderr)
                return 1
            for index, plugin in enumerate(plugins):
                print(f"  {index}: {plugin.get('id', '?') if isinstance(plugin, dict) else '?'}", file=sys.stderr)
            try:
                choice = input("Plugin index to edit, or q to stop: ").strip()
                if choice == "q":
                    return 1
                index = int(choice) if choice else error.index
                if index is None or index < 0 or index >= len(plugins) or not isinstance(plugins[index], dict):
                    raise ValueError()
                field = input(f"Field [{error.field or 'id'}]: ").strip() or error.field or "id"
                if field not in {"id", "repository", "directory", "commit", "bundle_version", "enabled", "depends_on", "mautic_majors"}:
                    raise ValueError()
                value = input("New value (JSON for boolean or lists): ")
                if field in {"enabled", "depends_on", "mautic_majors"}:
                    value = json.loads(value)
                plugins[index][field] = value
                changed = True
            except (ValueError, EOFError):
                print("Invalid selection or value.", file=sys.stderr)
            except KeyboardInterrupt:
                return 1
    if changed:
        try:
            if input(f"Save validated changes to {path}? [yes/no]: ").strip() != "yes":
                return 1
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as output:
                temporary = Path(output.name)
                json.dump(registry, output, indent=2)
                output.write("\n")
            try:
                os.chmod(temporary, stat.S_IMODE(path.stat().st_mode))
                os.replace(temporary, path)
            finally:
                temporary.unlink(missing_ok=True)
        except (OSError, EOFError, KeyboardInterrupt) as error:
            print("Cannot save registry: " + str(error), file=sys.stderr)
            return 1
    return 0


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
    if command in ("registry", "review") and args:
        path, *options = args
        require_ses = "--require-ses" in options
        interactive = "--interactive" in options
        sources = "--sources" in options
        versions = [item.split("=", 1)[1] for item in options if item.startswith("--mautic-version=")]
        if any(item not in ("--require-ses", "--interactive", "--sources") and not item.startswith("--mautic-version=") for item in options) or len(versions) > 1:
            fail("invalid registry options")
        version = versions[0] if versions else None
        if command == "review":
            return review(path, require_ses, version, sources, interactive)
        plugins = load_registry(path, require_ses, version)
        for plugin in plugins:
            print("|".join([plugin["id"], plugin["repository"], plugin["commit"], plugin["directory"], plugin["bundle_version"]]))
    elif command == "metadata" and len(args) == 2:
        verify_metadata(Path(args[0]).read_text(encoding="utf-8"), args[1])
    elif command == "bundle" and len(args) == 2:
        verify_bundle(args[0], args[1])
    elif command == "extract" and len(args) == 1:
        extract(args[0])
    elif command == "digest" and len(args) == 1:
        digest = hashlib.sha256(json.dumps(files(args[0]),sort_keys=True,separators=(",", ":")).encode()).hexdigest()
        print(digest)
    else:
        fail("usage: registry|review REGISTRY [options] | metadata FILE VERSION | extract DIRECTORY | digest DIRECTORY")


if __name__ == "__main__":
    sys.exit(main())
