#!/bin/bash

apt-get install -y --no-install-recommends adminer apache2-utils

create_tool_credentials() (
  local user=$1 credentials=$2 htpasswd_file=$3 password
  set -o noclobber
  password=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
  [[ ${#password} == 48 ]] || fail "Could not generate the $user password."
  printf '%s\n' "$password" | htpasswd -niB "$user" > "$htpasswd_file"
  chown root:www-data "$htpasswd_file"
  chmod 0640 "$htpasswd_file"
  printf 'Username: %s\nPassword: %s\n' "$user" "$password" > "$credentials"
)

create_tool_credentials adminer "$ADMINER_CREDENTIALS" /etc/nginx/mautic-adminer.htpasswd
