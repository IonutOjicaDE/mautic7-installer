#!/bin/bash

existing=$(mariadb --batch --skip-column-names <<SQL
SELECT EXISTS(SELECT 1 FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = '$DB_NAME')
    OR EXISTS(SELECT 1 FROM mysql.user WHERE User = '$DB_USER' AND Host = 'localhost');
SQL
)
[[ "$existing" == 0 ]] || fail 'The Mautic database or database user already exists.'

(
  set -o noclobber
  printf 'Host: localhost\nDatabase: %s\nUser: %s\nPassword: %s\n' \
    "$DB_NAME" "$DB_USER" "$DB_PASSWORD" > "$DB_CREDENTIALS"
)
mariadb <<SQL
CREATE DATABASE \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASSWORD';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_USER'@'localhost';
SQL
