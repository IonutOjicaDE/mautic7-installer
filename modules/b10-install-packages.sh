#!/bin/bash

[[ $(. /etc/os-release; printf '%s:%s' "${ID:-}" "${VERSION_CODENAME:-}") == debian:trixie ]] ||
  fail 'The PHP repository configuration requires Debian 13 (trixie).'
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y wget ca-certificates

(
  keyring_dir=$(mktemp -d)
  trap 'rm -rf -- "$keyring_dir"' EXIT
  wget -nv -O "$keyring_dir/debsuryorg-archive-keyring.deb" \
    https://packages.sury.org/debsuryorg-archive-keyring.deb
  dpkg -i "$keyring_dir/debsuryorg-archive-keyring.deb"
)
sury_source=/etc/apt/sources.list.d/mautic-sury-php.sources
if [[ ! -e "$sury_source" && ! -L "$sury_source" ]]; then
  (
    umask 022
    set -o noclobber
    cat > "$sury_source" <<'SOURCE'
Types: deb
URIs: https://packages.sury.org/php/
Suites: trixie
Components: main
Signed-By: /usr/share/keyrings/debsuryorg-archive-keyring.gpg
SOURCE
  )
fi
apt-get update
apt-get install -y nginx mariadb-server unzip git lego sendemail libio-socket-ssl-perl libnet-ssleay-perl \
  "php${PHP_VERSION}-"{cli,fpm,mysql,mbstring,xml,curl,gd,intl,zip,bcmath,imap}
"php$PHP_VERSION" -r 'exit(extension_loaded("imap") ? 0 : 1);' ||
  fail 'PHP CLI did not load IMAP.'
"/usr/sbin/php-fpm$PHP_VERSION" -m | grep -Fx imap >/dev/null ||
  fail 'PHP-FPM did not load IMAP.'
systemctl enable --now mariadb nginx "php${PHP_VERSION}-fpm"
