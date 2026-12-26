#!/bin/bash

[[ -n "$RESTORE_BACKUP" ]] || return 0

(
  client_options=$(mktemp)
  trap 'rm -f -- "$client_options"' EXIT
  printf '[client]\nuser=%s\npassword=%s\n' "$DB_USER" "$DB_PASSWORD" > "$client_options"
  mariadb --defaults-extra-file="$client_options" --binary-mode "$DB_NAME" < "$restore_stage/database.sql"
)

mv -T -- "$restore_stage/mautic" "$MAUTIC_FOLDER"
install -d -o www-data -g www-data -m 0755 "$MAUTIC_FOLDER/var/cache" "$MAUTIC_FOLDER/var/logs"
(
  local_config="$MAUTIC_FOLDER/config/local.php"
  new_config=$(mktemp "$MAUTIC_FOLDER/config/.local.php.XXXXXX")
  trap 'rm -f -- "$new_config"' EXIT
  printf '%s\0' "$DB_NAME" "$DB_USER" "$DB_PASSWORD" "$MAUTIC_URL" |
    runuser -u www-data -- "php$PHP_VERSION" -r '
      require $argv[1];
      if (!is_array($parameters ?? null)) {
          exit(1);
      }
      [$parameters["db_name"], $parameters["db_user"], $parameters["db_password"], $parameters["site_url"]]
          = explode("\0", rtrim(stream_get_contents(STDIN), "\0"));
      $parameters["db_host"] = "localhost";
      $parameters["db_port"] = "3306";
      echo "<?php\n\n\$parameters = ", var_export($parameters, true), ";\n";
    ' "$local_config" > "$new_config"
  chown www-data:www-data "$new_config"
  chmod 0640 "$new_config"
  mv -fT -- "$new_config" "$local_config"
)
(
  cd "$MAUTIC_FOLDER"
  timeout --kill-after=5s 110s runuser -u www-data -- "php$PHP_VERSION" \
    -d memory_limit=512M bin/console cache:warmup --env=prod --no-debug --no-interaction
)
