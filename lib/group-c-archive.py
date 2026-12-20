#!/usr/bin/env python3
"""Validate/extract trusted full-release ZIPs; enforce immutable code ownership.
Called only by root-controlled group-C Bash code. Never executes archive code.
"""
import hashlib
import json
import os
import re
import stat
import sys
import zipfile
from pathlib import Path

MUTABLE = {"var": 0o700, "media/files": 0o750, "media/images": 0o755}
# Uploaded files are private by default; Mautic serves tracked downloads via PHP.
EXCLUDED = tuple(MUTABLE) + ("config",)
REQUIRED = ("index.php", "bin/console", "composer.json", "composer.lock", "app/release_metadata.json",
            "app/console-application.php", "vendor/autoload.php", "vendor/composer/installed.json")
MAX_BYTES = 4 * 1024**3


def require(condition, message):
    if not condition:
        raise ValueError(message)


def inside(path, roots):
    return any(path == r or path.startswith(r + "/") for r in roots)


def regular(path):
    st = path.lstat()
    require(stat.S_ISREG(st.st_mode) and st.st_nlink == 1, "Non-regular or hard-linked file")
    return st


def safe_root(path):
    st = path.lstat()
    require(stat.S_ISDIR(st.st_mode) and st.st_uid == 0 and not st.st_mode & 0o7022, "Unsafe application root")


def json_file(path):
    regular(path)
    with path.open(encoding="utf-8") as f:
        return json.load(f)


def validate_layout(root, version, php):
    for name in REQUIRED:
        regular(root / name)
    meta = json_file(root / "app/release_metadata.json")
    # A custom security tag can retain the upstream application version.
    base = re.sub(r"-security\.[1-9][0-9]*$", "", version)
    require(meta.get("version") in {version, base}, "Unexpected Mautic version")
    def vt(s):
        require(isinstance(s, str) and re.fullmatch(r"\d+\.\d+\.\d+", s), "Invalid PHP version metadata")
        return tuple(map(int, s.split(".")))
    require(vt(meta["minimum_php_version"]) <= vt(php) <= vt(meta["maximum_php_version"]), "Unsupported PHP version")
    composer = json_file(root / "composer.json")
    require(composer.get("name") == "mautic/mautic", "Only the full distribution layout is supported")
    cfg = composer.get("config", {})
    require(not any(k in cfg for k in ("audit", "policy")), "Custom audit policy requires manual review")
    require(composer.get("extra", {}).get("public-dir", ".") == ".", "Unexpected document root")
    lock = json_file(root / "composer.lock")
    installed = json_file(root / "vendor/composer/installed.json")
    def packages(items):
        require(isinstance(items, list) and bool(items), "Missing dependency metadata")
        result = {}
        for p in items:
            name = p["name"]
            require(name not in result, "Duplicate package metadata")
            result[name] = (p["version"], p.get("source", {}).get("reference"), p.get("dist", {}).get("reference"))
        return result
    require(packages(lock["packages"]) == packages(installed["packages"]), "Installed production packages differ from lock")
    require(installed.get("dev") is False, "Development dependencies are not allowed")
    dist = root / "plugins/GrapesJsBuilderBundle/Assets/library/js/dist"
    require(dist.is_dir() and any(p.is_file() for p in dist.rglob("*.js")), "Missing built GrapesJS assets")


def extract(zip_path, root, version, php):
    safe_root(root)
    require(not any(root.iterdir()), "Extraction directory is not empty")
    with zipfile.ZipFile(zip_path) as z:
        infos = z.infolist()
        require(0 < len(infos) <= 250_000 and sum(i.file_size for i in infos) <= MAX_BYTES, "Archive size limit")
        seen = set()
        for item in infos:
            name = item.orig_filename
            if name.startswith("./"):
                name = name[2:]
            if name == "" and item.is_dir():
                continue
            name = name.rstrip("/") if item.is_dir() else name
            require(name and len(name) <= 1024 and not name.startswith("/") and "\\" not in name
                    and not any(ord(c) < 32 or ord(c) == 127 for c in name)
                    and all(c not in ("", ".", "..") for c in name.split("/")), "Unsafe ZIP member")
            require(name not in seen, "Duplicate ZIP member")
            seen.add(name)
            ftype = stat.S_IFMT(item.external_attr >> 16)
            require(ftype in (0, stat.S_IFDIR if item.is_dir() else stat.S_IFREG), "ZIP link or special file")
            require(item.file_size <= 512 * 1024**2 and not item.flag_bits & 1, "Oversize or encrypted ZIP member")
            require(name not in {"config/local.php", "app/config/local.php", ".env.local", ".env.local.php"}, "Preconfigured archive rejected")
            require(not inside(name, (".git", "node_modules")), "Source/build tree rejected")
            dst = root / name
            if item.is_dir():
                dst.mkdir(parents=True, exist_ok=True, mode=0o755)
                require(dst.is_dir() and not dst.is_symlink(), "Conflicting ZIP directory")
            else:
                dst.parent.mkdir(parents=True, exist_ok=True, mode=0o755)
                with z.open(item) as src, dst.open("xb") as out:
                    remaining = item.file_size
                    while remaining:
                        chunk = src.read(min(remaining, 1024*1024))
                        require(bool(chunk), "Truncated ZIP member")
                        out.write(chunk)
                        remaining -= len(chunk)
                    require(not src.read(1), "Incorrect ZIP member length")
                dst.chmod(0o755 if item.external_attr >> 16 & 0o111 else 0o644)
    config = root / "config"
    if config.exists():
        require(config.is_dir() and all(p.name == ".gitkeep" and p.is_file() for p in config.iterdir()), "Initial config must contain only .gitkeep")
    validate_layout(root, version, php)


def walk_code(root):
    """Never descend into runtime-controlled trees."""
    safe_root(root)
    for current, dirs, files in os.walk(root, followlinks=False):
        p = Path(current)
        for name in list(dirs):
            child = p / name
            rel = child.relative_to(root).as_posix()
            if inside(rel, EXCLUDED):
                dirs.remove(name)
                continue
            safe_root(child)
        for name in files:
            child = p / name
            rel = child.relative_to(root).as_posix()
            require(not inside(rel, EXCLUDED), "Mutable directory replaced by file")
            st = regular(child)
            require(st.st_uid == 0 and not st.st_mode & 0o7022, "Writable/non-root code")
            yield rel, child


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def manifest(root):
    return {name: digest(path) for name, path in walk_code(root)}


def verify_manifest(root, expected_file):
    expected = json_file(expected_file)
    require(isinstance(expected, dict) and all(n in expected for n in REQUIRED), "Invalid artifact manifest")
    # Additional root-owned files are allowed (later approved plugins). Original code is immutable.
    actual = dict(walk_code(root))
    for name, checksum in expected.items():
        require(name in actual and digest(actual[name]) == checksum, "Original artifact file missing or changed")


def prepare(root, uid, gid):
    """Only on unpublished, root-controlled staging tree."""
    safe_root(root)
    for rel, mode in {**MUTABLE, "config": 0o700}.items():
        target = root / rel
        target.mkdir(parents=True, exist_ok=True, mode=0o755)
        # Every descendant still belongs to root and was extracted without links.
        for current, dirs, files in os.walk(target, followlinks=False, topdown=False):
            p = Path(current)
            safe_root(p)
            for name in files:
                child = p / name
                require(regular(child).st_uid == 0, "Unsafe staging file")
                os.chown(child, uid, gid, follow_symlinks=False)
                child.chmod(0o644 if rel == "media/images" else 0o640 if rel == "media/files" else 0o600)
            for name in dirs:
                require(not (p / name).is_symlink(), "Unsafe staging directory")
            os.chown(p, uid, gid, follow_symlinks=False)
            p.chmod(mode)
    for rel in ("var/cache", "var/logs", "var/tmp"):
        p = root / rel
        if not p.exists():
            p.mkdir(mode=0o700)
            os.chown(p, uid, gid, follow_symlinks=False)


def check_runtime(root, uid, gid, sealed):
    safe_root(root)
    for rel, mode in MUTABLE.items():
        st = (root / rel).lstat()
        require(stat.S_ISDIR(st.st_mode) and (st.st_uid, st.st_gid, stat.S_IMODE(st.st_mode)) == (uid, gid, mode), "Unsafe runtime directory")
    for rel in ("var/cache", "var/logs", "var/tmp"):
        st = (root / rel).lstat()
        require(stat.S_ISDIR(st.st_mode) and st.st_uid == uid and not st.st_mode & 0o022, "Unsafe runtime subdirectory")
    config = root / "config"
    st = config.lstat()
    require(stat.S_ISDIR(st.st_mode), "Unsafe configuration directory")
    expected = (0, gid, 0o750) if sealed else (uid, gid, 0o700)
    require((st.st_uid, st.st_gid, stat.S_IMODE(st.st_mode)) == expected, "Unexpected configuration directory mode")
    # Configuration may contain only files, plus root-managed config subdirectories after sealing.
    for current, dirs, files in os.walk(config, followlinks=False):
        for name in dirs:
            p = Path(current) / name
            st = p.lstat()
            require(stat.S_ISDIR(st.st_mode) and st.st_uid == (0 if sealed else uid) and st.st_gid == gid and stat.S_IMODE(st.st_mode) in ({0o750, 0o700} if sealed else {0o700}), "Unsafe config subdirectory")
        for name in files:
            st = regular(Path(current) / name)
            require(st.st_uid == (0 if sealed else uid) and st.st_gid == gid and stat.S_IMODE(st.st_mode) in ({0o640, 0o600} if sealed else {0o600}), "Unsafe config file")
    if sealed:
        require(regular(config / "local.php").st_gid == gid, "Incorrect local config group")


def seal(root, uid, gid):
    # Before public/local web access. Revoke directory writes first; do not
    # follow links or recursively chown any runtime data outside config.
    safe_root(root)
    config = root / "config"
    st = config.lstat()
    require(stat.S_ISDIR(st.st_mode) and st.st_uid in (0, uid) and st.st_gid == gid, "Unsafe config directory")
    local = config / "local.php"
    regular(local)
    # Full-release install starts with an empty config directory (possibly .gitkeep).
    # Any unexpected file needs review rather than root adoption of runtime code.
    require(all(p.name in {"local.php", ".gitkeep"} for p in config.iterdir()), "Unexpected configuration during initialization")
    os.chown(config, 0, gid, follow_symlinks=False)
    config.chmod(0o750)
    for p in config.iterdir():
        st = regular(p)
        require(st.st_uid in (0, uid) and st.st_gid == gid, "Unexpected config owner")
        os.chown(p, 0, gid, follow_symlinks=False)
        p.chmod(0o640)
    check_runtime(root, uid, gid, True)


def main():
    cmd, path, *args = sys.argv[1:]
    root = Path(path)
    if cmd == "extract":
        extract(Path(args[0]), root, args[1], args[2])
    elif cmd == "manifest":
        print(json.dumps(manifest(root), separators=(",", ":"), sort_keys=True))
    elif cmd == "verify":
        verify_manifest(root, Path(args[0]))
        validate_layout(root, args[1], args[2])
    elif cmd == "prepare":
        prepare(root, int(args[0]), int(args[1]))
    elif cmd == "permissions":
        check_runtime(root, int(args[0]), int(args[1]), args[2] == "sealed")
        # Also validate additions to the immutable tree.
        for _ in walk_code(root):
            pass
    elif cmd == "seal":
        seal(root, int(args[0]), int(args[1]))
    else:
        raise ValueError("Unknown archive helper operation")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile, RuntimeError) as e:
        # Do not log paths controlled by an archive or secret file contents.
        print("Group C filesystem validation failed: " + (str(e) if isinstance(e, ValueError) else type(e).__name__), file=sys.stderr)
        sys.exit(1)
