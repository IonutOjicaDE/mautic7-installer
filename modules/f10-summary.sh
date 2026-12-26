#!/bin/bash

installation_summary() {
  printf 'Mautic %s is initialized in %s.\n' "$MAUTIC_VERSION" "$MAUTIC_FOLDER"
  printf 'Mautic: %s/\n' "$MAUTIC_URL"
  printf 'Adminer: %s/adminer.php\n' "$MAUTIC_URL"
  printf 'Mautic Commands: %s/commands.php\n' "$MAUTIC_URL"
  printf 'Daily backups: /var/backups/mautic/ (01:10 server time).\n'
  if [[ -n "$RESTORE_BACKUP" ]]; then
    printf 'Use the Mautic administrator account from the recovered installation.\n'
  else
    printf 'Administrator credentials: %s\n' "$ADMIN_CREDENTIALS"
  fi
  printf 'Database credentials: %s\n' "$DB_CREDENTIALS"
  printf 'Adminer HTTP authentication: %s\n' "$ADMINER_CREDENTIALS"
  printf 'Mautic Commands HTTP authentication: %s\n' "$COMMANDS_CREDENTIALS"
  if [[ -n "${PLUGIN_INSTALL_REPORT:-}" ]]; then
    printf '\nPlugins:\n%s\n' "$PLUGIN_INSTALL_REPORT"
  fi
}

installation_summary
