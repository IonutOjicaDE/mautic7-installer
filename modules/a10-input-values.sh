#!/bin/bash

if [[ -n "$RESTORE_BACKUP" ]]; then
  backup_manifest=$(tar -xOzf "$RESTORE_BACKUP" -- manifest)
  [[ "$backup_manifest" == mautic7-backup-v1$'\n'* ]] || fail 'Unsupported backup format.'
  MAUTIC_VERSION=${backup_manifest#*$'\n'}
  printf 'Recovering Mautic %s from %s\n' "$MAUTIC_VERSION" "$RESTORE_BACKUP"
else
  read -r -p 'Mautic 7 release version (e.g. 7.2.2): ' MAUTIC_VERSION
fi
[[ "$MAUTIC_VERSION" =~ ^7\.[0-9]+\.[0-9]+$ ]] || fail 'Enter a stable Mautic 7 release version.'
read -r -p 'Public Mautic hostname (e.g. mautic.example.com): ' MAUTIC_HOST
MAUTIC_HOST=${MAUTIC_HOST,,}
[[ ${#MAUTIC_HOST} -le 253 &&
   "$MAUTIC_HOST" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$ ]] ||
  fail 'Enter a public DNS hostname without a URL scheme or path.'
read -r -p 'Mautic administrator email: ' ADMIN_EMAIL
[[ "$ADMIN_EMAIL" =~ ^[a-zA-Z0-9_.+%-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]] ||
  fail 'Enter a valid administrator email address.'

printf '\nSMTP settings for the final report and credentials sent to %s.\n' "$ADMIN_EMAIL"
read -r -p 'SMTP hostname: ' INSTALL_SMTP_HOST
[[ "$INSTALL_SMTP_HOST" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*[a-zA-Z0-9]$ ]] ||
  fail 'Enter an SMTP hostname without a port.'
read -r -p 'SMTP STARTTLS port [587]: ' INSTALL_SMTP_PORT
INSTALL_SMTP_PORT=${INSTALL_SMTP_PORT:-587}
[[ "$INSTALL_SMTP_PORT" =~ ^[1-9][0-9]{0,4}$ ]] && (( INSTALL_SMTP_PORT <= 65535 )) ||
  fail 'Enter a valid SMTP port.'
read -r -p 'SMTP sender email: ' INSTALL_SMTP_FROM
[[ "$INSTALL_SMTP_FROM" =~ ^[a-zA-Z0-9_.+%-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]] ||
  fail 'Enter a valid SMTP sender email.'
read -r -p 'SMTP username: ' INSTALL_SMTP_USER
[[ -n "$INSTALL_SMTP_USER" ]] || fail 'The SMTP username is required.'
read -rs -p 'SMTP password: ' INSTALL_SMTP_PASSWORD
printf '\n'
[[ -n "$INSTALL_SMTP_PASSWORD" ]] || fail 'The SMTP password is required.'
PLUGIN_SOURCE=''
if [[ -z "$RESTORE_BACKUP" ]]; then
  read -r -p 'Directory with Mautic 7 plugin bundles (Enter to skip): ' PLUGIN_SOURCE
fi
if [[ -n "$PLUGIN_SOURCE" ]]; then
  [[ -d "$PLUGIN_SOURCE" ]] || fail 'The plugin directory does not exist.'
  PLUGIN_SOURCE=$(realpath -- "$PLUGIN_SOURCE")
fi
PHP_VERSION=8.5
MAUTIC_FOLDER=/var/www/mautic
DB_NAME=mautic
DB_USER=mauticuser
DB_CREDENTIALS=/root/mautic-database.txt
ADMIN_CREDENTIALS=/root/mautic-admin.txt
ADMINER_CREDENTIALS=/root/mautic-adminer.txt
COMMANDS_CREDENTIALS=/root/mautic-commands.txt
MAUTIC_URL="https://$MAUTIC_HOST"

[[ ! -e "$MAUTIC_FOLDER" && ! -L "$MAUTIC_FOLDER" ]] || fail "$MAUTIC_FOLDER already exists."
[[ ! -e "$DB_CREDENTIALS" && ! -L "$DB_CREDENTIALS" ]] || fail "$DB_CREDENTIALS already exists."
[[ ! -e "$ADMIN_CREDENTIALS" && ! -L "$ADMIN_CREDENTIALS" ]] || fail "$ADMIN_CREDENTIALS already exists."
for credential_file in "$ADMINER_CREDENTIALS" "$COMMANDS_CREDENTIALS"; do
  [[ ! -e "$credential_file" && ! -L "$credential_file" ]] || fail "$credential_file already exists."
done

printf '\nMautic %s | PHP %s | MariaDB | Nginx\n' "$MAUTIC_VERSION" "$PHP_VERSION"
printf 'Application directory: %s\nAdminer and Mautic Commands are included.\n' "$MAUTIC_FOLDER"
printf 'Plugin source: %s\n' "${PLUGIN_SOURCE:-none}"
printf 'Public URL: %s\nDNS must already point to this server and ports 80/443 must be reachable.\n' "$MAUTIC_URL"
printf 'Final report and generated credentials: %s via %s:%s (STARTTLS).\n' \
  "$ADMIN_EMAIL" "$INSTALL_SMTP_HOST" "$INSTALL_SMTP_PORT"
printf 'Continuing requests a certificate and accepts the Let\x27s Encrypt subscriber agreement.\n'
read -r -p 'Start installation? [y/N] ' confirmation
case "${confirmation,,}" in
  y|yes|da) ;;
  *) printf 'Installation cancelled.\n'; exit 0 ;;
esac
