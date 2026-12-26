#!/bin/bash

[[ -z "$RESTORE_BACKUP" ]] || return 0

(
  release_dir=$(mktemp -d)
  trap 'rm -rf -- "$release_dir"' EXIT
  release_url="https://github.com/mautic/mautic/releases/download/$MAUTIC_VERSION/$MAUTIC_VERSION.zip"
  wget -nv -O "$release_dir/mautic.zip" "$release_url"
  umask 022
  unzip -q "$release_dir/mautic.zip" -d "$release_dir/application"
  app_dir="$release_dir/application"
  if [[ -f "$app_dir/docroot/index.php" ]]; then
    app_dir="$app_dir/docroot"
  fi
  [[ -f "$app_dir/index.php" && -f "$app_dir/bin/console" && -f "$app_dir/vendor/autoload.php" ]] ||
    fail 'The downloaded ZIP does not contain the expected Mautic layout.'

  install -d -m 0755 "$MAUTIC_FOLDER"
  cp -R "$app_dir/." "$MAUTIC_FOLDER/"
  for directory in config var var/cache var/logs media media/files media/images translations; do
    install -d -o www-data -g www-data -m 0755 "$MAUTIC_FOLDER/$directory"
  done
)
