#!/bin/bash

if (
  umask 077
  message=$(mktemp) || exit 1
  trap 'rm -f -- "$message"' EXIT

  attachments=("$DB_CREDENTIALS" "$ADMINER_CREDENTIALS" "$COMMANDS_CREDENTIALS")
  if [[ -z "$RESTORE_BACKUP" ]]; then attachments+=("$ADMIN_CREDENTIALS"); fi
  for attachment in "${attachments[@]}"; do
    [[ -s "$attachment" ]] || exit 1
  done
  {
    installation_summary
    printf '\nThe credentials generated during this run are attached.\n'
  } > "$message" || exit 1

  sendemail=/usr/bin/sendemail
  if [[ ! -x "$sendemail" ]]; then sendemail=/usr/bin/sendEmail; fi
  [[ -x "$sendemail" ]] || exit 1
  printf '%s\n' "$INSTALL_SMTP_PASSWORD" |
    timeout --kill-after=5s 120s /usr/bin/perl "$module_dir/f21-sendemail-verified.pl" \
      "$sendemail" "$INSTALL_SMTP_HOST" -s "$INSTALL_SMTP_HOST:$INSTALL_SMTP_PORT" \
      -f "$INSTALL_SMTP_FROM" -t "$ADMIN_EMAIL" -xu "$INSTALL_SMTP_USER" \
      -u "Mautic installation report for $MAUTIC_HOST" -o tls=yes -o message-charset=utf-8 \
      -o "message-file=$message" -a "${attachments[@]}"
) > /dev/null 2>&1; then
  unset INSTALL_SMTP_PASSWORD
  printf 'SMTP accepted the installation report and credentials for %s.\n' "$ADMIN_EMAIL"
else
  unset INSTALL_SMTP_PASSWORD
  fail 'Mautic is configured, but email delivery could not be confirmed. The credentials remain in the private files shown above.'
fi
