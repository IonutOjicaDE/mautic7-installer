#!/bin/bash

[[ -z "$RESTORE_BACKUP" ]] || return 0

(
  set -o noclobber
  printf 'Username: admin\nEmail: %s\nPassword: %s\n' \
    "$ADMIN_EMAIL" "$ADMIN_PASSWORD" > "$ADMIN_CREDENTIALS"
)

(
  cd "$MAUTIC_FOLDER"
  umask 027
  # Feed arguments through stdin so passwords are absent from the OS command line.
  printf '%s\0' bin/console mautic:install "$MAUTIC_URL" \
    --no-interaction --force --env=prod --no-debug \
    --db_driver=pdo_mysql --db_host=localhost "--db_name=$DB_NAME" \
    "--db_user=$DB_USER" "--db_password=$DB_PASSWORD" \
    --admin_username=admin --admin_firstname=Mautic --admin_lastname=Admin \
    "--admin_email=$ADMIN_EMAIL" "--admin_password=$ADMIN_PASSWORD" |
    runuser -u www-data -- "php$PHP_VERSION" -d memory_limit=512M -r '
      $argv = $_SERVER["argv"] = explode("\0", rtrim(stream_get_contents(STDIN), "\0"));
      $argc = $_SERVER["argc"] = count($argv);
      require "bin/console";
    '
)
[[ -s "$MAUTIC_FOLDER/config/local.php" ]] || fail 'Mautic did not create its configuration.'
