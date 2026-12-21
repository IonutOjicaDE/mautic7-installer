#!/usr/bin/env python3
"""Read-only backup selection and restore preflight."""
import argparse
import contextlib
import hashlib
import importlib.util
import os
from pathlib import Path
import stat
import subprocess
import sys

spec = importlib.util.spec_from_file_location("backup_catalog", Path(__file__).with_name("backup-catalog.py"))
catalog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)


def trusted_directory(path):
    if not path.is_absolute() or ".." in path.parts:
        raise ValueError("Backup directory must be an absolute canonical path")
    for part in (path, *path.parents):
        info = part.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022:
            raise ValueError(f"Unsafe backup directory: {part}")
    catalog.private(path, True)


def available(directory):
    names = []
    for entry in directory.iterdir():
        if catalog.NAME.fullmatch(entry.name) and not entry.is_symlink() and entry.is_dir():
            if (entry / "backup.meta").is_file() and not (entry / "backup.meta").is_symlink():
                catalog.timestamp(entry.name)
                names.append(entry.name)
    return sorted(names, reverse=True)


def choose(names, requested, interactive):
    if requested:
        if requested not in names:
            raise ValueError("Requested backup is unavailable")
        return requested
    if not interactive:
        raise ValueError("Use --backup NAME when input is not interactive")
    for index, name in enumerate(names, 1):
        print(f"{index}. {name}")
    answer = input("Select backup number (0 cancels): ").strip()
    if not answer.isdecimal() or not 1 <= int(answer) <= len(names):
        raise ValueError("Selection cancelled or invalid")
    return names[int(answer) - 1]


def database_name(instance):
    return "m7" + hashlib.sha256(instance.encode()).hexdigest()[:24]


def target_conflicts(instance):
    import pwd

    paths = [
        f"/var/www/mautic/{instance}", f"/var/www/mautic-control/{instance}",
        f"/var/www/mautic-acme/{instance}", f"/var/lib/mautic-runtime/{instance}",
        f"/etc/mautic-installer/instances/{instance}", f"/var/lib/mautic-installer/{instance}",
        f"/etc/nginx/mautic-installer/{instance}-routes.conf",
        f"/etc/nginx/conf.d/mautic-installer-{instance}.conf",
        f"/etc/nginx/conf.d/mautic-installer-{instance}-tls.conf",
        f"/etc/logrotate.d/mautic7-{instance}",
        f"/etc/letsencrypt/live/mautic-{instance}",
        f"/etc/letsencrypt/archive/mautic-{instance}",
        f"/etc/letsencrypt/renewal/mautic-{instance}.conf",
    ]
    for job in ("email", "hit", "segments", "campaigns-update", "campaigns-trigger", "backup", "health", "backup-recovery"):
        paths.append(f"/etc/systemd/system/mautic7-{instance}-{job}.service")
        if job not in ("email", "hit", "backup-recovery"):
            paths.append(f"/etc/systemd/system/mautic7-{instance}-{job}.timer")
    paths.extend(str(p) for p in Path("/etc/php").glob(f"*/fpm/pool.d/mautic-installer-{instance}.conf"))
    conflicts = [p for p in paths if os.path.lexists(p)]
    try:
        pwd.getpwnam(database_name(instance))
        conflicts.append("Unix runtime account")
    except KeyError:
        pass
    return conflicts


def database_conflicts(instance):
    db = database_name(instance)
    query = (f"SELECT 'database' FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='{db}' "
             f"UNION ALL SELECT 'database account' FROM mysql.user WHERE User='{db}';")
    try:
        result = subprocess.run(
            ["mariadb", "--no-defaults", "--protocol=socket", "--user=root", "--batch",
             "--skip-column-names", "--execute", query],
            capture_output=True, text=True, timeout=15, check=True,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise ValueError("Cannot verify MariaDB through the local root socket") from error
    return result.stdout.splitlines()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--instance", required=True)
    parser.add_argument("--directory", type=Path, help="Absolute path to the backup sets directory")
    parser.add_argument("--backup", help="Backup directory name")
    parser.add_argument("--list", action="store_true", help="List available sets without verifying their contents")
    parser.add_argument("--select-only", action="store_true", help="Verify and print the selected backup name")
    args = parser.parse_args()
    if not catalog.INSTANCE.fullmatch(args.instance):
        parser.error("Invalid instance")
    if os.name != "posix" or os.geteuid() != 0:
        parser.error("Run as root on the target Linux server")
    directory = args.directory or Path("/var/backups/mautic") / args.instance
    trusted_directory(directory)
    names = available(directory)
    if not names:
        raise ValueError("No versioned backup sets found")
    if args.list:
        print("\n".join(names))
        return 0
    with contextlib.redirect_stdout(sys.stderr if args.select_only else sys.stdout):
        name = choose(names, args.backup, sys.stdin.isatty())
    catalog.verify(directory / name, args.instance, name)
    if args.select_only:
        print(name)
        return 0
    print(f"Verified backup: {name}")
    conflicts = target_conflicts(args.instance)
    try:
        conflicts.extend(database_conflicts(args.instance))
    except ValueError:
        for conflict in conflicts:
            print(f"Existing target resource: {conflict}", file=sys.stderr)
        raise
    if conflicts:
        print("Existing target resources:")
        for conflict in conflicts:
            print(f"  {conflict}")
        return 3
    print("No target conflicts detected in the checked paths or MariaDB.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, EOFError) as error:
        print(f"Restore preflight: {error}", file=sys.stderr)
        sys.exit(2)
