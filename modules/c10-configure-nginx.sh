#!/bin/bash

ACME_WEBROOT=/var/www/mautic-acme
install -d -m 0755 "$ACME_WEBROOT"
(
  set -o noclobber
  cat > /etc/nginx/conf.d/mautic-http.conf <<NGINX
server {
    listen 80;
    listen [::]:80;
    server_name $MAUTIC_HOST;

    location ^~ /.well-known/acme-challenge/ {
        root $ACME_WEBROOT;
        try_files \$uri =404;
    }

    location / {
        return 301 $MAUTIC_URL\$request_uri;
    }
}
NGINX
)
nginx -t
systemctl reload nginx
