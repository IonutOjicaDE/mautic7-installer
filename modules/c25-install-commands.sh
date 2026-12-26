#!/bin/bash

install -d -m 0755 /usr/local/lib/mautic-installer
install -d -o www-data -g www-data -m 0750 /var/lib/mautic-jobs
install -d -m 0755 /var/lib/mautic-locks
if [[ ! -e /var/lib/mautic-locks/jobs.lock ]]; then
  install -m 0644 /dev/null /var/lib/mautic-locks/jobs.lock
fi
commands_download_dir=$(mktemp -d)
commands_source_url=https://raw.githubusercontent.com/IonutOjicaDE/mautic7-commands/main
if ! wget -q -O "$commands_download_dir/commands.php" "$commands_source_url/commands.php" ||
   ! wget -q -O "$commands_download_dir/commands.sh" "$commands_source_url/commands.sh"; then
  rm -rf -- "$commands_download_dir"
  fail 'Could not download Mautic Commands files.'
fi
install -m 0644 "$commands_download_dir/commands.php" /usr/local/lib/mautic-installer/commands.php
install -m 0755 "$commands_download_dir/commands.sh" /usr/local/lib/mautic-installer/commands.sh
rm -rf -- "$commands_download_dir"
create_tool_credentials commands "$COMMANDS_CREDENTIALS" /etc/nginx/mautic-commands.htpasswd
