#!/usr/bin/env python3
"""Extract a trusted application backup into an empty root-owned staging directory."""
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import sys
import tarfile


def extract(archive, destination):
    root = Path(destination)
    if not root.is_dir() or root.is_symlink() or any(root.iterdir()):
        raise ValueError("Destination must be an empty directory")
    seen = set()
    total = 0
    with tarfile.open(archive, "r|gz") as tar:
        for member in tar:
            name = member.name
            while name.startswith("./"):
                name = name[2:]
            if name in ("", ".") and member.isdir():
                continue
            parts = name.split("/")
            if (not name or len(name) > 1024 or name.startswith("/") or "\\" in name
                    or any(ord(c) < 32 or ord(c) == 127 for c in name)
                    or any(p in ("", ".", "..") for p in parts)
                    or name in seen or len(seen) >= 1_000_000):
                raise ValueError("Unsafe or duplicate archive path")
            seen.add(name)
            path = root.joinpath(*PurePosixPath(name).parts)
            if member.isdir():
                path.mkdir(parents=True, exist_ok=True, mode=0o755)
            elif member.isfile():
                total += member.size
                if member.size < 0 or total > 1024**4:
                    raise ValueError("Archive exceeds the extraction limit")
                path.parent.mkdir(parents=True, exist_ok=True, mode=0o755)
                source = tar.extractfile(member)
                if source is None:
                    raise ValueError("Unreadable archive member")
                with source, path.open("xb") as output:
                    shutil.copyfileobj(source, output, 1024 * 1024)
                path.chmod(0o755 if member.mode & 0o111 else 0o644)
            else:
                raise ValueError("Links and special files are not supported")
    for required in ("config/local.php", "bin/console", "vendor/autoload.php"):
        path = root / required
        if not path.is_file() or not stat.S_ISREG(path.lstat().st_mode):
            raise ValueError(f"Missing application file: {required}")
    queue = root / "var/queue"
    if queue.exists() and any(p.is_file() for p in queue.rglob("*")):
        raise ValueError("Backup contains queued messages; review before restoring")


if __name__ == "__main__":
    try:
        extract(sys.argv[1], sys.argv[2])
    except (OSError, ValueError, tarfile.TarError, IndexError) as error:
        print(f"Restore extraction: {error}", file=sys.stderr)
        sys.exit(1)
