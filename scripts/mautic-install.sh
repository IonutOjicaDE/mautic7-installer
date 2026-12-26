#!/bin/bash
set -Eeuo pipefail
umask 077

# Execute the modules in this order.
modules=(
  # A - Configuration
  a10-input-values.sh
  a15-prepare-restore.sh
  a20-create-password.sh
  # B - Runtime, database and application
  b10-install-packages.sh
  b20-create-database.sh
  b30-install-mautic.sh
  b35-restore-mautic.sh
  b50-initialize-mautic.sh
  # C - Web access
  c05-copy-plugins.sh
  c10-configure-nginx.sh
  c20-install-adminer.sh
  c25-install-commands.sh
  c30-configure-https.sh
  # E - Scheduled Mautic jobs and workers
  e20-configure-systemd-jobs.sh
  e30-configure-backups.sh
  # F - Summary
  f10-summary.sh
  f20-send-installation-email.sh
)

if [[ "${1:-}" == --list ]]; then
  printf '%s\n' "${modules[@]}"
  exit 0
fi
if (( EUID != 0 )); then
  printf 'Run this installer as root.\n' >&2
  exit 1
fi

fail() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

RESTORE_BACKUP=''
case "$#" in
  0) ;;
  2) [[ "$1" == --restore && -f "$2" ]] || fail 'Usage: mautic-install.sh [--restore BACKUP.tar.gz]'
     RESTORE_BACKUP=$(realpath -- "$2") ;;
  *) fail 'Usage: mautic-install.sh [--restore BACKUP.tar.gz]' ;;
esac
work_dir=''
restore_stage=''
cleanup_installation() {
  if [[ -n "$restore_stage" ]]; then rm -rf -- "$restore_stage"; fi
  if [[ -n "$work_dir" ]]; then rm -rf -- "$work_dir"; fi
}
trap cleanup_installation EXIT

source_dir=$(dirname -- "${BASH_SOURCE[0]}")
module_dir="$source_dir/../modules"
if [[ ! -f "$module_dir/${modules[0]}" ]]; then
  work_dir=$(mktemp -d)
  archive_url=https://github.com/IonutOjicaDE/mautic7-installer/archive/refs/heads/main.tar.gz
  printf 'Downloading installer files...\n'
  wget -q -O "$work_dir/installer.tar.gz" "$archive_url"
  tar -xzf "$work_dir/installer.tar.gz" -C "$work_dir"
  module_dir="$work_dir/mautic7-installer-main/modules"
fi

for module in "${modules[@]}"; do
  [[ -f "$module_dir/$module" ]] || fail "Missing module: $module"
done

printf '\nMautic 7 installer | Debian 13\n'
for module in "${modules[@]}"; do
  printf '\n== %s ==\n' "${module%.sh}"
  source "$module_dir/$module"
done
