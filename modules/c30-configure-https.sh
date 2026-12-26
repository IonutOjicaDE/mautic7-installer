#!/bin/bash

acme_dir=/etc/mautic-acme
install -d -m 0700 "$acme_dir"
lego_args=(--path "$acme_dir" --email "$ADMIN_EMAIL" --domains "$MAUTIC_HOST"
  --http --http.webroot "$ACME_WEBROOT")
(
  # Nginx needs to read challenge files. ACME account and key files stay inside the private directory.
  umask 022
  timeout --kill-after=5s 240s /usr/bin/lego "${lego_args[@]}" --accept-tos run
)

(
  set -o noclobber
  cat > /etc/nginx/conf.d/mautic-https.conf <<NGINX
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name $MAUTIC_HOST;
    ssl_certificate $acme_dir/certificates/$MAUTIC_HOST.crt;
    ssl_certificate_key $acme_dir/certificates/$MAUTIC_HOST.key;
    ssl_protocols TLSv1.2 TLSv1.3;

    root $MAUTIC_FOLDER;
    index index.php;
    if (-f /run/mautic-backup/active) { return 503; }

    location / {
        try_files \$uri /index.php\$is_args\$args;
    }

    location ~ ^/index\\.php(/|\$) {
        fastcgi_split_path_info ^(.+\\.php)(/.*)\$;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$document_root/index.php;
        fastcgi_param PATH_INFO \$fastcgi_path_info;
        fastcgi_pass unix:/run/php/php$PHP_VERSION-fpm.sock;
    }

    location ~ ^/(app|bin|config|src|var|vendor|node_modules)(/|\$) { return 404; }
    location ~ /\\. { return 404; }
    location ~* \\.(php[0-9]*|phtml|phar|sql|log|ya?ml|twig|lock)(/|\$) { return 404; }
    location = /adminer.php {
        auth_basic "Adminer";
        auth_basic_user_file /etc/nginx/mautic-adminer.htpasswd;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME /usr/share/adminer/adminer.php;
        fastcgi_param HTTP_AUTHORIZATION "";
        fastcgi_pass unix:/run/php/php$PHP_VERSION-fpm.sock;
    }

    location = /commands.php {
        auth_basic "Mautic Commands";
        auth_basic_user_file /etc/nginx/mautic-commands.htpasswd;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME /usr/local/lib/mautic-installer/commands.php;
        fastcgi_param MAUTIC_COMMANDS_USER \$remote_user;
        fastcgi_param HTTP_AUTHORIZATION "";
        fastcgi_read_timeout 75s;
        fastcgi_pass unix:/run/php/php$PHP_VERSION-fpm.sock;
    }
}
NGINX
)
if ! nginx -t || ! systemctl reload nginx; then
  rm -f -- /etc/nginx/conf.d/mautic-https.conf
  fail 'Could not activate the HTTPS site.'
fi

cat > /etc/systemd/system/mautic-acme-renew.service <<UNIT
[Unit]
Description=Renew the Mautic HTTPS certificate
Wants=network-online.target nginx.service
After=network-online.target nginx.service

[Service]
Type=oneshot
UMask=0022
ExecStart=/usr/bin/lego --path $acme_dir --email ${ADMIN_EMAIL//%/%%} --domains $MAUTIC_HOST --http --http.webroot $ACME_WEBROOT renew --no-random-sleep --renew-hook "/usr/bin/systemctl reload nginx"
TimeoutStartSec=5min
UNIT

cat > /etc/systemd/system/mautic-acme-renew.timer <<'UNIT'
[Unit]
Description=Check the Mautic HTTPS certificate daily

[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now mautic-acme-renew.timer
