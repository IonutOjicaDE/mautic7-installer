#!/bin/bash
# Group C: approved full-release installation, isolated runtime, local DB and TLS.
# Every write occurs under the dispatcher's host lock. No dependency resolution.
source "$MI_LIB_DIR/group-b.sh" || return 1

mi_c_paths() {
    local digest
    digest=$(printf '%s' "$MI_INSTANCE" | sha256sum) || return 1
    MI_C_USER=m7${digest:0:24}; MI_C_DB=$MI_C_USER
    MI_C_PHP=/usr/bin/php${MI_CONFIG[PHP_VERSION]}
    MI_C_FPM=/usr/sbin/php-fpm${MI_CONFIG[PHP_VERSION]}
    MI_C_FPM_SERVICE=php${MI_CONFIG[PHP_VERSION]}-fpm.service
    MI_C_COMPOSER_DIR=/usr/local/lib/mautic-installer
    MI_C_COMPOSER=$MI_C_COMPOSER_DIR/composer-${MI_CONFIG[COMPOSER_VERSION]:-unset}.phar
    MI_C_HOME=/var/lib/mautic-runtime/$MI_INSTANCE
    MI_C_CONTROL=/var/www/mautic-control/$MI_INSTANCE
    MI_C_ACME=/var/www/mautic-acme/$MI_INSTANCE
    MI_C_ROUTES=/etc/nginx/mautic-installer/$MI_INSTANCE-routes.conf
    MI_C_HTTP=/etc/nginx/conf.d/mautic-installer-$MI_INSTANCE.conf
    MI_C_HTTPS=/etc/nginx/conf.d/mautic-installer-$MI_INSTANCE-tls.conf
    MI_C_POOL=/etc/php/${MI_CONFIG[PHP_VERSION]}/fpm/pool.d/mautic-installer-$MI_INSTANCE.conf
    MI_C_SOCKET=/run/php/mautic-$MI_INSTANCE.sock
    MI_C_CERTNAME=mautic-$MI_INSTANCE
    MI_C_CERTDIR=/etc/letsencrypt/live/$MI_C_CERTNAME
    MI_C_CERT_ARCHIVE=/etc/letsencrypt/archive/$MI_C_CERTNAME
    MI_C_RENEWAL=/etc/letsencrypt/renewal/$MI_C_CERTNAME.conf
    MI_C_HOOK=/etc/letsencrypt/renewal-hooks/deploy/mautic-installer-nginx-reload
    MI_C_SCHEME=https; MI_C_PORT=443
    if [[ ${MI_CONFIG[TLS_MODE]} == disabled ]]; then MI_C_SCHEME=http; MI_C_PORT=80; fi
    MI_C_URL=$MI_C_SCHEME://${MI_CONFIG[DOMAIN]}
    MI_C_ACME_SERVER=https://acme-v02.api.letsencrypt.org/directory
    if [[ ${MI_CONFIG[TLS_MODE]} == staging ]]; then MI_C_ACME_SERVER=https://acme-staging-v02.api.letsencrypt.org/directory; fi
    MI_C_ADMIN_EMAIL=${MI_CONFIG[MAUTIC_ADMIN_EMAIL]:-}
    MI_C_ACME_EMAIL=${MI_CONFIG[ACME_EMAIL]:-$MI_C_ADMIN_EMAIL}
    MI_C_IDENTITY_TEXT="schema=1 instance=$MI_INSTANCE account=$MI_C_USER home=$MI_C_HOME"
    MI_C_DB_TEXT="schema=1 instance=$MI_INSTANCE database=$MI_C_DB user=$MI_C_USER host=localhost"
    MI_C_ARTIFACT_TEXT="schema=1 version=${MI_CONFIG[MAUTIC_VERSION]} sha256=${MI_CONFIG[ARTIFACT_SHA256],,} php=${MI_CONFIG[PHP_VERSION]} layout=full"
    MI_C_INSTALL_TEXT="schema=1 instance=$MI_INSTANCE url=$MI_C_URL admin=${MI_CONFIG[MAUTIC_ADMIN_USERNAME]}"
    MI_C_TLS_TEXT="schema=1 domain=${MI_CONFIG[DOMAIN]} mode=${MI_CONFIG[TLS_MODE]} webroot=$MI_C_ACME"
    MI_C_READY_TEXT="schema=1 instance=$MI_INSTANCE ready=yes"
}
mi_c_public_dir() {
    mi_safe_path "$1" || return 1
    if [[ ! -e $1 ]]; then install -d -o root -g root -m 755 -- "$1" || return 1; fi
    mi_safe_path "$1" && [[ -d $1 && $(stat -c '%u:%g:%a' -- "$1") == 0:0:755 ]]
}
mi_c_public_dir_status() {
    mi_safe_path "$1" || return 20
    [[ -e $1 ]] || return 10
    [[ -d $1 && $(stat -c '%u:%g:%a' -- "$1") == 0:0:755 ]] || return 20
}
mi_c_record_status() {
    local file=$MI_STATE_DIR/$1 expected=$2
    mi_safe_path "$file" || return 20
    [[ -e $file ]] || return 10
    mi_private_file "$file" && cmp -s -- "$file" <(printf '%s\n' "$expected") || { mi_error "Existing state differs: $1; manual review required"; return 20; }
}
mi_c_record() {
    local rc
    mi_c_record_status "$1" "$2"; rc=$?
    case $rc in 0) return 0;; 10);; *) return 1;; esac
    mi_ensure_private_dir "$MI_STATE_DIR" && printf '%s\n' "$2" | mi_atomic_write "$MI_STATE_DIR/$1"
}
mi_c_not_started() {
    local rc
    mi_c_record_status c70.intent "$MI_C_INSTALL_TEXT"; rc=$?
    [[ $rc == 10 ]] || { mi_error 'Initialization already attempted; no automatic destructive repair'; return 1; }
}
mi_c_allow_missing() { local result; "$@"; result=$?; [[ $result == 0 || $result == 10 ]]; }
mi_c_sha() { local h; h=$(sha256sum -- "$1") || return 1; [[ ${h%% *} == "${2,,}" ]]; }
mi_c_fetch() {
    # Only HTTPS, including redirects. No shell execution of a downloaded installer.
    curl --proto '=https' --proto-redir '=https' --fail --location --silent --show-error \
        --connect-timeout 20 --max-time "$3" --max-filesize "$4" --output "$2" "$1"
}
mi_c_as_user() (
    cd / || return 1
    # Clean environment, explicit PHP version and an isolated runtime home.
    runuser -u "$MI_C_USER" -- env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME="$MI_C_HOME" \
        APP_ENV=prod APP_DEBUG=0 "$@"
)
mi_c_php() { mi_c_as_user "$MI_C_PHP" -d memory_limit=512M -d date.timezone=UTC -d zend.assertions=-1 -d display_errors=0 "$@"; }
mi_c_php_actual() { "$MI_C_PHP" -r 'echo PHP_VERSION;'; }

# c10: independently pinned Composer PHAR. Never execute Composer as root.
mi_c_composer_input() {
    [[ ${MI_CONFIG[COMPOSER_VERSION]:-} =~ ^2\.[0-9]+\.[0-9]+$ && ${MI_CONFIG[COMPOSER_SHA256]:-} =~ ^[a-fA-F0-9]{64}$ && ! ${MI_CONFIG[COMPOSER_SHA256]} =~ ^0{64}$ ]] || mi_error 'Set a verified COMPOSER_VERSION and COMPOSER_SHA256 first'
}
mi_c_composer_version() {
    local output
    output=$(cd / && runuser -u nobody -- env -i HOME=/nonexistent PATH=/usr/bin:/bin LANG=C.UTF-8 \
        "$MI_C_PHP" "$1" --no-plugins --no-scripts --version 2>/dev/null) || return 1
    [[ $output == "Composer version ${MI_CONFIG[COMPOSER_VERSION]} "* || $output == "Composer version ${MI_CONFIG[COMPOSER_VERSION]}" ]]
}
mi_c_composer_verify() {
    mi_c_composer_input && mi_safe_path "$MI_C_COMPOSER" && [[ -x $MI_C_PHP ]] || return 20
    [[ -e $MI_C_COMPOSER ]] || return 10
    [[ -f $MI_C_COMPOSER && $(stat -c '%u:%g:%a:%h' -- "$MI_C_COMPOSER") == 0:0:644:1 ]] && \
        mi_c_sha "$MI_C_COMPOSER" "${MI_CONFIG[COMPOSER_SHA256]}" && mi_c_composer_version "$MI_C_COMPOSER" || return 20
}
mi_c_composer_check() {
    mi_b_php_verify && mi_c_composer_input && mi_require_commands runuser curl sha256sum && mi_c_allow_missing mi_c_composer_verify
}
mi_c_composer_apply() (
    local tmp
    mi_c_public_dir "$MI_C_COMPOSER_DIR" || return 1
    tmp=$(mktemp -- "$MI_C_COMPOSER_DIR/.composer.XXXXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    mi_c_fetch "https://getcomposer.org/download/${MI_CONFIG[COMPOSER_VERSION]}/composer.phar" "$tmp" 180 10000000 && \
        mi_c_sha "$tmp" "${MI_CONFIG[COMPOSER_SHA256]}" && chmod 644 -- "$tmp" && mi_c_composer_version "$tmp" || return 1
    [[ ! -e $MI_C_COMPOSER && ! -L $MI_C_COMPOSER ]] && mv -nT -- "$tmp" "$MI_C_COMPOSER" && [[ ! -e $tmp ]]
)

# c20: deterministic names avoid truncated usernames and SQL wildcard grants.
mi_c_identity_status() {
    local rec group_line user_line shadow rc name pw uid gid gecos home shell members
    mi_c_record_status c20.identity "$MI_C_IDENTITY_TEXT"; rec=$?
    [[ $rec == 0 || $rec == 10 ]] || return 20
    group_line=$(getent group "$MI_C_USER"); rc=$?; [[ $rc == 0 || $rc == 2 ]] || return 20
    user_line=$(getent passwd "$MI_C_USER"); rc=$?; [[ $rc == 0 || $rc == 2 ]] || return 20
    if [[ $rec == 10 ]]; then
        [[ -z $group_line && -z $user_line && ! -e $MI_C_HOME && ! -L $MI_C_HOME ]] || { mi_error 'Unmanaged runtime identity'; return 20; }
        return 10
    fi
    if [[ -z $group_line || -z $user_line ]]; then
        [[ ! -e $MI_C_HOME && ! -L $MI_C_HOME && -z $user_line ]] || return 20
        if [[ -n $group_line ]]; then
            IFS=: read -r name pw gid members <<< "$group_line"
            [[ $name == "$MI_C_USER" && $gid =~ ^[1-9][0-9]{0,2}$ && -z $members ]] || return 20
        fi
        return 10
    fi
    IFS=: read -r name pw gid members <<< "$group_line"
    [[ $name == "$MI_C_USER" && $gid =~ ^[1-9][0-9]{0,2}$ && -z $members ]] || return 20
    MI_C_GID=$gid
    IFS=: read -r name pw uid gid gecos home shell <<< "$user_line"
    [[ $name == "$MI_C_USER" && $uid =~ ^[1-9][0-9]{0,2}$ && $gid == "$MI_C_GID" && $home == "$MI_C_HOME" && $shell == /usr/sbin/nologin ]] || return 20
    MI_C_UID=$uid
    [[ $(id -G "$MI_C_USER") == "$MI_C_GID" ]] || return 20
    shadow=$(getent shadow "$MI_C_USER") || return 20
    IFS=: read -r name pw _ <<< "$shadow"
    [[ $name == "$MI_C_USER" && ( $pw == '!'* || $pw == '*'* ) ]] || return 20
    return 0
}
mi_c_home_status() {
    mi_safe_path "$(dirname -- "$MI_C_HOME")" || return 20
    [[ ! -L $MI_C_HOME ]] || return 20
    [[ -e $MI_C_HOME ]] || return 10
    [[ -d $MI_C_HOME && $(stat -c '%u:%g:%a' -- "$MI_C_HOME") == "$MI_C_UID:$MI_C_GID:700" ]] || return 20
    # Do not write into a runtime-owned directory as root.
    mi_c_as_user test ! -L "$MI_C_HOME/sessions" || return 20
    if ! mi_c_as_user test -e "$MI_C_HOME/sessions"; then return 10; fi
    mi_c_as_user test -d "$MI_C_HOME/sessions" && \
        [[ $(mi_c_as_user stat -c '%u:%g:%a' -- "$MI_C_HOME/sessions") == "$MI_C_UID:$MI_C_GID:700" ]] || return 20
}
mi_c_user_verify() { mi_c_identity_status || return $?; mi_c_home_status; }
mi_c_user_check() { mi_b_base_ready && mi_require_commands getent id groupadd useradd runuser && mi_c_allow_missing mi_c_user_verify; }
mi_c_user_apply() {
    local rc
    mi_c_record c20.identity "$MI_C_IDENTITY_TEXT" || return 1
    if ! getent group "$MI_C_USER" >/dev/null; then groupadd --system "$MI_C_USER" || return 1; fi
    if ! getent passwd "$MI_C_USER" >/dev/null; then
        useradd --system --gid "$MI_C_USER" --no-create-home --home-dir "$MI_C_HOME" --shell /usr/sbin/nologin --password '!' "$MI_C_USER" || return 1
    fi
    mi_c_identity_status && mi_c_public_dir "$(dirname -- "$MI_C_HOME")" || return 1
    mi_c_home_status; rc=$?
    [[ $rc == 0 || $rc == 10 ]] || return 1
    if [[ ! -e $MI_C_HOME ]]; then install -d -o "$MI_C_UID" -g "$MI_C_GID" -m 700 -- "$MI_C_HOME" || return 1; fi
    if ! mi_c_as_user test -e "$MI_C_HOME/sessions"; then mi_c_as_user mkdir -m 700 -- "$MI_C_HOME/sessions" || return 1; fi
    mi_c_home_status
}

# c30: local MariaDB socket root, instance-scoped grants, credentials on stdin.
mi_c_sql_root() { mariadb --no-defaults --protocol=socket --user=root --batch --skip-column-names --raw; }
mi_c_db_secret() {
    local value
    value=$(mi_secret_get "$MI_SECRETS_DIR" DB_PASSWORD) || return 1
    [[ $value =~ ^[a-f0-9]{64}$ ]] || return 1
    printf '%s' "$value"
}
mi_c_db_payload() {
    local value
    value=$(mi_c_db_secret) || return 1
    printf '{"db":"%s","user":"%s","db_password":"%s"}\n' "$MI_C_DB" "$MI_C_USER" "$value"
}
mi_c_db_auth() { mi_c_db_payload | mi_c_php "$MI_LIB_DIR/group-c-install.php" "$1" "$MI_APP_DIR"; }
mi_c_db_inventory() {
    local output
    output=$(mi_c_sql_root <<SQL
SELECT (SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$MI_C_DB'),
       (SELECT COUNT(*) FROM mysql.user WHERE User='$MI_C_USER' AND Host='localhost'),
       (SELECT COUNT(*) FROM mysql.user WHERE User='$MI_C_USER'),
       (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$MI_C_DB');
SQL
    ) || return 20
    [[ $output =~ ^[01][[:blank:]][01][[:blank:]][0-9]+[[:blank:]][0-9]+$ ]] || return 20
    read -r MI_C_DB_EXISTS MI_C_DB_USER_EXISTS MI_C_DB_USERS MI_C_DB_TABLES <<< "$output"
    [[ $MI_C_DB_USERS == "$MI_C_DB_USER_EXISTS" ]] || { mi_error 'Unexpected database account host'; return 20; }
}
mi_c_db_grants() {
    local output usage="GRANT USAGE ON *.* TO \`$MI_C_USER\`@\`localhost\`" scoped="GRANT ALL PRIVILEGES ON \`$MI_C_DB\`.* TO \`$MI_C_USER\`@\`localhost\`"
    local -a lines=()
    output=$(printf "SHOW GRANTS FOR '%s'@'localhost';\n" "$MI_C_USER" | mi_c_sql_root) || return 20
    mapfile -t lines <<< "$output"
    local auth=${lines[0]#"$usage"}
    [[ ${lines[0]} == "$usage"* ]] || return 20
    local native_hash="'\\*[A-Fa-f0-9]{40}'"
    [[ $auth =~ ^\ IDENTIFIED\ BY\ PASSWORD\ $native_hash$ || $auth =~ ^\ IDENTIFIED\ VIA\ mysql_native_password\ USING\ $native_hash$ ]] || return 20
    if [[ ${#lines[@]} == 1 ]]; then return 10; fi
    [[ ${#lines[@]} == 2 && ${lines[1]} == "$scoped" ]] || { mi_error 'Unexpected database grants; manual review required'; return 20; }
}
mi_c_db_verify() {
    local rec col rc
    mi_c_user_verify && mi_b_db_verify && mi_c_db_secret >/dev/null && mi_c_as_user test -r "$MI_LIB_DIR/group-c-install.php" || return 20
    mi_c_record_status c30.database "$MI_C_DB_TEXT"; rec=$?
    [[ $rec == 0 || $rec == 10 ]] || return 20
    mi_c_db_inventory || return 20
    if [[ $rec == 10 ]]; then
        [[ $MI_C_DB_EXISTS == 0 && $MI_C_DB_USER_EXISTS == 0 ]] || { mi_error 'Unmanaged database or user'; return 20; }
        return 10
    fi
    if [[ $MI_C_DB_EXISTS == 1 ]]; then
        col=$(printf "SELECT DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='%s';\n" "$MI_C_DB" | mi_c_sql_root) || return 20
        [[ $col == $'utf8mb4\tutf8mb4_unicode_ci' ]] || return 20
    fi
    if [[ $MI_C_DB_USER_EXISTS == 1 ]]; then
        mi_c_db_auth db-auth-only || return 20
        mi_c_db_grants; rc=$?
        [[ $rc == 0 || $rc == 10 ]] || return 20
    else rc=10; fi
    if [[ $MI_C_DB_EXISTS == 0 || $MI_C_DB_USER_EXISTS == 0 || $rc == 10 ]]; then
        [[ $MI_C_DB_TABLES == 0 ]] && mi_c_not_started || return 20
        return 10
    fi
    mi_c_db_auth db-auth || return 20
}
mi_c_db_check() { mi_b_base_ready && mi_c_allow_missing mi_c_db_verify; }
mi_c_db_apply() {
    local value rc
    mi_c_not_started && mi_c_record c30.database "$MI_C_DB_TEXT" && mi_c_db_inventory || return 1
    [[ $MI_C_DB_TABLES == 0 ]] || return 1
    if [[ $MI_C_DB_EXISTS == 0 ]]; then
        printf 'CREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;\n' "$MI_C_DB" | mi_c_sql_root >/dev/null || return 1
    fi
    if [[ $MI_C_DB_USER_EXISTS == 0 ]]; then
        value=$(mi_c_db_secret) || return 1
        printf "CREATE USER '%s'@'localhost' IDENTIFIED BY '%s';\n" "$MI_C_USER" "$value" | mi_c_sql_root >/dev/null 2>&1 || { mi_error 'Database account creation failed'; return 1; }
    fi
    mi_c_db_auth db-auth-only || return 1
    mi_c_db_grants; rc=$?
    case $rc in 0) :;; 10) printf "GRANT ALL PRIVILEGES ON \`%s\`.* TO '%s'@'localhost';\n" "$MI_C_DB" "$MI_C_USER" | mi_c_sql_root >/dev/null || return 1;; *) return 1;; esac
    mi_c_db_auth db-auth
}

# c40: full-release ZIP only; compare installed package metadata to the lock.
mi_c_archive() { python3 "$MI_LIB_DIR/group-c-archive.py" "$@"; }
mi_c_deploy_verify() {
    local rec php
    mi_c_record_status c40.artifact "$MI_C_ARTIFACT_TEXT"; rec=$?
    [[ $rec == 0 || $rec == 10 ]] && mi_safe_path "$MI_APP_DIR" || return 20
    if [[ ! -e $MI_APP_DIR ]]; then mi_c_not_started || return 20; return 10; fi
    [[ $rec == 0 && -d $MI_APP_DIR ]] && mi_private_file "$MI_STATE_DIR/c40-manifest.json" || return 20
    php=$(mi_c_php_actual) || return 20
    mi_c_archive verify "$MI_APP_DIR" "$MI_STATE_DIR/c40-manifest.json" "${MI_CONFIG[MAUTIC_VERSION]}" "$php" || return 20
}
mi_c_deploy_check() {
    mi_c_user_verify && mi_c_composer_verify && mi_b_imap_verify && mi_require_commands python3 curl sha256sum && \
        mi_c_as_user test -r "$MI_LIB_DIR/group-c-install.php" && mi_c_allow_missing mi_c_deploy_verify
}
mi_c_composer_run() {
    mi_c_php "$MI_C_COMPOSER" --no-plugins --no-scripts --no-interaction "$@"
}
mi_c_deploy_apply() (
    local parent stage tree zip php
    mi_c_not_started && [[ ! -e $MI_APP_DIR && ! -L $MI_APP_DIR ]] || return 1
    parent=$(dirname -- "$MI_APP_DIR") || return 1
    mi_c_public_dir "$parent" || return 1
    stage=$(mktemp -d -- "$parent/.stage-$MI_INSTANCE.XXXXXXXX") || return 1
    # Stage is created here under a root-owned parent; never delete a live tree.
    trap 'rm -rf -- "$stage"' EXIT
    tree=$stage/tree; zip=$stage/release.zip
    (umask 077; mi_c_fetch "${MI_CONFIG[ARTIFACT_URL]}" "$zip" 1800 1073741824) || return 1
    mi_c_sha "$zip" "${MI_CONFIG[ARTIFACT_SHA256]}" || { mi_error 'Artifact SHA-256 mismatch'; return 1; }
    mkdir -m 755 -- "$tree" || return 1
    php=$(mi_c_php_actual) || return 1
    (umask 022; mi_c_archive extract "$tree" "$zip" "${MI_CONFIG[MAUTIC_VERSION]}" "$php") || return 1
    # Make the immutable staging tree traversable for the unprivileged Composer checks.
    chmod 755 -- "$stage" || return 1
    mi_c_composer_run --working-dir="$tree" validate --no-check-publish --no-check-all && \
        mi_c_composer_run --working-dir="$tree" check-platform-reqs --no-dev && \
        mi_c_composer_run --working-dir="$tree" audit --locked --no-dev || return 1
    chmod 700 -- "$stage" || return 1
    mi_c_identity_status && mi_c_archive prepare "$tree" "$MI_C_UID" "$MI_C_GID" && \
        mi_c_archive permissions "$tree" "$MI_C_UID" "$MI_C_GID" initial || return 1
    mi_c_record c40.artifact "$MI_C_ARTIFACT_TEXT" && \
        mi_c_archive manifest "$tree" | mi_atomic_write "$MI_STATE_DIR/c40-manifest.json" || return 1
    [[ ! -e $MI_APP_DIR && ! -L $MI_APP_DIR ]] && mv -nT -- "$tree" "$MI_APP_DIR" && [[ ! -e $tree ]]
)

# c50: one pool and one managed vhost per instance. The public gate is not
# opened by group C. The private probe gate opens after config sealing (c80).
mi_c_web_texts() {
    local public_rule= http_body= cookie_secure=0 probe_https="''"
    if [[ ${MI_CONFIG[TLS_MODE]} == production ]]; then
        public_rule="    if (-f $MI_C_CONTROL/live) { set \$mi_block 0; }"
    fi
    if [[ ${MI_CONFIG[TLS_MODE]} != disabled ]]; then cookie_secure=1; probe_https=on; fi
    MI_C_ROUTE_TEXT=$(cat <<NGINX
# Managed by mautic7-installer. Only the exact front controller executes PHP.
    root $MI_APP_DIR;
    index index.php;
    client_max_body_size 32m;
    disable_symlinks on from=\$document_root;
    add_header X-Content-Type-Options nosniff always;
    set \$mi_block 1;
    if (\$mi_installer_socket = 1) { set \$mi_block 0; }
$public_rule
    if (!-f $MI_C_CONTROL/ready) { set \$mi_block 1; }
    if (-f $MI_C_CONTROL/backup-in-progress) { return 503; }
    if (-f $MI_C_CONTROL/restore-in-progress) { return 503; }
    location = /__mautic_installer_probe {
        if (\$remote_addr !~ "^(127\\.0\\.0\\.1|::1)$") { return 404; }
        default_type text/plain;
        return 200 "$MI_INSTANCE";
    }
    location = /index.php {
        if (\$mi_block = 1) { return 503; }
        include fastcgi_params;
        fastcgi_param HTTPS \$mi_probe_https if_not_empty;
        fastcgi_param SCRIPT_FILENAME \$document_root/index.php;
        fastcgi_param HTTP_AUTHORIZATION \$http_authorization;
        fastcgi_param HTTP_PROXY "";
        fastcgi_pass unix:$MI_C_SOCKET;
        fastcgi_read_timeout 120s;
    }
    location ~* \\.php(?:/|$) { return 404; }
    location ~ (^|/)\\. { return 404; }
    location ~* ^/(?:config|vendor|var|bin|build|patches|node_modules|translations|media/files)(?:/|$) { return 404; }
    location ~* ^/media/images/.+\\.(?:png|jpe?g|gif|webp|avif|ico)$ {
        if (\$mi_block = 1) { return 503; }
        try_files \$uri =404;
    }
    location ~* ^/(?:assets|media/(?:css|js|libraries)|themes/[^/]+|plugins/[^/]+/Assets|app/assets|app/bundles/[^/]+/Assets)/.+\\.(?:css|js|mjs|png|jpe?g|gif|webp|avif|svg|ico|woff2?|ttf|eot|otf)$ {
        if (\$mi_block = 1) { return 503; }
        try_files \$uri /index.php\$is_args\$args;
    }
    location ~* ^/(?:app|plugins|themes|assets|media)(?:/|$) { return 404; }
    location ~* \\.(?:ya?ml|ini|sql|log|bak|lock|twig|md|json|dist)$ { return 404; }
    location = /favicon.ico {
        if (\$mi_block = 1) { return 503; }
        try_files \$uri =404;
    }
    location = /robots.txt {
        if (\$mi_block = 1) { return 503; }
        try_files \$uri =404;
    }
    location / {
        if (\$mi_block = 1) { return 503; }
        rewrite ^ /index.php last;
    }
NGINX
    ) || return 1
    if [[ ${MI_CONFIG[TLS_MODE]} == disabled ]]; then
        http_body=$(printf '    set $mi_installer_socket 0;\n    set $mi_probe_https %s;\n    include %s;' "''" "$MI_C_ROUTES")
    else
        http_body=$(cat <<NGINX
    location = /__mautic_installer_probe {
        if (\$remote_addr !~ "^(127\\.0\\.0\\.1|::1)$") { return 404; }
        default_type text/plain;
        return 200 "$MI_INSTANCE";
    }
    location ^~ /.well-known/acme-challenge/ {
        root $MI_C_ACME;
        default_type text/plain;
        disable_symlinks on;
        try_files \$uri =404;
    }
    location / { return 308 https://${MI_CONFIG[DOMAIN]}\$request_uri; }
NGINX
        ) || return 1
    fi
    MI_C_HTTP_TEXT=$(cat <<NGINX
# Managed by mautic7-installer.
server {
    listen 80;
    listen [::]:80;
    server_name ${MI_CONFIG[DOMAIN]};
$http_body
}
server {
    listen unix:$MI_C_CONTROL/probe/http.sock;
    server_name ${MI_CONFIG[DOMAIN]};
    set \$mi_installer_socket 1;
    set \$mi_probe_https $probe_https;
    include $MI_C_ROUTES;
}
NGINX
    ) || return 1
    MI_C_POOL_TEXT=$(cat <<FPM
; Managed by mautic7-installer.
[mautic-$MI_INSTANCE]
user = $MI_C_USER
group = $MI_C_USER
listen = $MI_C_SOCKET
listen.owner = www-data
listen.group = www-data
listen.mode = 0660
pm = ondemand
pm.max_children = 2
pm.process_idle_timeout = 10s
pm.max_requests = 500
clear_env = yes
security.limit_extensions = .php
chdir = $MI_APP_DIR
env[MAUTIC_BACKUP_CONTROL] = $MI_C_CONTROL
php_admin_value[auto_prepend_file] = $MI_LIB_DIR/group-c-web-guard.php
php_admin_value[session.save_path] = $MI_C_HOME/sessions
php_admin_value[session.cookie_httponly] = 1
php_admin_value[session.cookie_secure] = $cookie_secure
php_admin_value[session.use_strict_mode] = 1
php_admin_value[display_errors] = 0
php_admin_value[memory_limit] = 256M
FPM
    ) || return 1
    MI_C_HTTPS_TEXT=$(cat <<NGINX
# Managed by mautic7-installer. Certbot uses webroot, not the nginx editor.
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name ${MI_CONFIG[DOMAIN]};
    ssl_certificate $MI_C_CERTDIR/fullchain.pem;
    ssl_certificate_key $MI_C_CERTDIR/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    set \$mi_installer_socket 0;
    set \$mi_probe_https '';
    include $MI_C_ROUTES;
}
NGINX
    ) || return 1
}
mi_c_hostname_available() {
    local file domain attributes rc
    domain=${MI_CONFIG[DOMAIN]}
    for file in "${MI_C_HTTP%/*}"/mautic-installer-*.conf; do
        [[ -e $file || -L $file ]] || continue
        [[ $file != "$MI_C_HTTP" ]] || continue
        mi_safe_path "$file" && [[ -f $file ]] || return 1
        if [[ $file == "$MI_C_HTTPS" ]] &&
            cmp -s -- "$file" <(printf '%s\n' "$MI_C_HTTPS_TEXT"); then
            continue
        fi
        attributes=$(awk -v domain="$domain" '
            $1 == "server_name" {
                for (i = 2; i <= NF; i++) {
                    name = tolower($i)
                    sub(/[.;]+$/, "", name)
                    if (name == domain) print "duplicate"
                    if ($i ~ /;$/) break
                }
            }
        ' "$file"); rc=$?
        [[ $rc == 0 ]] || return 1
        [[ -z $attributes ]] || { mi_error "Hostname $domain is already assigned in $file"; return 1; }
    done
}
mi_c_control_status() {
    local ready live marker
    mi_c_public_dir_status "$MI_C_CONTROL" || return $?
    mi_b_managed_status "$MI_C_CONTROL/ready" "$MI_C_READY_TEXT"; ready=$?
    mi_b_managed_status "$MI_C_CONTROL/live" "schema=1 instance=$MI_INSTANCE live=yes"; live=$?
    [[ $ready == 0 || $ready == 10 ]] && [[ $live == 0 || $live == 10 ]] || return 20
    if [[ $ready == 0 ]]; then mi_c_record_status c70.complete "$MI_C_INSTALL_TEXT" || return 20; fi
    if [[ $live == 0 ]]; then
        [[ $ready == 0 && ${MI_CONFIG[TLS_MODE]} == production ]] || return 20
        mi_state_status "$MI_STATE_DIR" c80; marker=$?
        case $marker in
            0) :;;
            10)
                mi_state_status "$MI_STATE_DIR" f40 && mi_c_identity_status &&
                    mi_c_archive permissions "$MI_APP_DIR" "$MI_C_UID" "$MI_C_GID" sealed || return 20;;
            *) return 20;;
        esac
    fi
    return 0
}
mi_c_web_files() {
    local missing=no rc path text
    mi_c_web_texts || return 20
    mi_c_hostname_available || return 20
    for path in "$MI_C_CONTROL" "$MI_C_ACME"; do
        mi_c_public_dir_status "$path"; rc=$?
        case $rc in 0);; 10) missing=yes;; *) return 20;; esac
    done
    if [[ -e $MI_C_CONTROL/probe || -L $MI_C_CONTROL/probe ]]; then
        mi_private_dir "$MI_C_CONTROL/probe" || return 20
    else
        missing=yes
    fi
    mi_c_control_status; rc=$?
    case $rc in 0);; 10) missing=yes;; *) return 20;; esac
    for path in "$MI_C_POOL" "$MI_C_ROUTES" "$MI_C_HTTP"; do
        case $path in "$MI_C_POOL") text=$MI_C_POOL_TEXT;; "$MI_C_ROUTES") text=$MI_C_ROUTE_TEXT;; *) text=$MI_C_HTTP_TEXT;; esac
        mi_b_managed_status "$path" "$text"; rc=$?
        case $rc in 0);; 10) missing=yes;; *) return 20;; esac
    done
    [[ $missing == no ]] || return 10
}
mi_c_http_probe() {
    local output
    output=$(curl --noproxy '*' --silent --show-error --fail --connect-timeout 5 --max-time 10 \
        --resolve "${MI_CONFIG[DOMAIN]}:80:127.0.0.1" "http://${MI_CONFIG[DOMAIN]}/__mautic_installer_probe") || return 1
    [[ $output == "$MI_INSTANCE" ]]
}
mi_c_web_verify() {
    mi_c_identity_status || return 20
    mi_c_web_files || return $?
    mi_request_lock_status "$MI_C_CONTROL/request.lock" "$MI_C_GID" || return $?
    mi_c_as_user test -r "$MI_LIB_DIR/group-c-web-guard.php" || return 20
    "$MI_C_FPM" -t && nginx -t || return 20
    mi_b_service "$MI_C_FPM_SERVICE" || return $?
    mi_b_service nginx.service || return $?
    [[ ! -L $MI_C_SOCKET ]] || return 20
    [[ -e $MI_C_SOCKET ]] || return 10
    [[ -S $MI_C_SOCKET && $(stat -c '%U:%G:%a' -- "$MI_C_SOCKET") == www-data:www-data:660 ]] || return 20
    [[ ! -L $MI_C_CONTROL/probe/http.sock ]] || return 20
    [[ -S $MI_C_CONTROL/probe/http.sock ]] || return 10
    mi_c_http_probe || return 10
}
mi_c_web_check() { mi_c_user_verify && mi_c_deploy_verify && mi_b_nginx_verify && mi_b_fpm_verify &&
    mi_c_as_user test -r "$MI_LIB_DIR/group-c-web-guard.php" && mi_c_allow_missing mi_c_web_verify; }
# Only newly created, exact managed files are removed on a failed transaction.
mi_c_remove_created() {
    local path
    for path in "$@"; do
        mi_safe_path "$path" && [[ -f $path ]] && rm -f -- "$path" || return 1
    done
}
mi_c_web_apply() (
    local path text rc retry
    local -a created=()
    mi_c_identity_status && mi_c_web_texts && mi_c_hostname_available &&
        mi_c_public_dir "$MI_C_CONTROL" && mi_c_public_dir "$MI_C_ACME" &&
        mi_ensure_private_dir "$MI_C_CONTROL/probe" && \
        mi_c_public_dir "$(dirname -- "$MI_C_ROUTES")" || return 1
    rc=0; mi_request_lock_status "$MI_C_CONTROL/request.lock" "$MI_C_GID" || rc=$?
    case $rc in
        0) :;;
        10) install -o root -g "$MI_C_GID" -m 640 /dev/null "$MI_C_CONTROL/request.lock" || return 1;;
        *) return 1;;
    esac
    for path in "$MI_C_POOL" "$MI_C_ROUTES" "$MI_C_HTTP"; do
        case $path in "$MI_C_POOL") text=$MI_C_POOL_TEXT;; "$MI_C_ROUTES") text=$MI_C_ROUTE_TEXT;; *) text=$MI_C_HTTP_TEXT;; esac
        mi_b_managed_status "$path" "$text"; rc=$?
        case $rc in 0) :;; 10)
            if mi_b_write_managed "$path" "$text"; then created+=("$path"); else mi_c_remove_created "${created[@]}"; return 1; fi;;
            *) mi_c_remove_created "${created[@]}"; return 1;;
        esac
    done
    if "$MI_C_FPM" -t && nginx -t && systemctl reload "$MI_C_FPM_SERVICE" && systemctl reload nginx.service; then
        for retry in {1..10}; do
            if mi_c_web_verify; then return 0; fi
            sleep 1
        done
    fi
    mi_c_remove_created "${created[@]}" || mi_error 'Could not remove newly created web configuration'
    "$MI_C_FPM" -t && systemctl reload "$MI_C_FPM_SERVICE" || mi_error 'FPM recovery requires manual review'
    nginx -t && systemctl reload nginx.service || mi_error 'Nginx recovery requires manual review'
    return 1
)

# c60: Certbot webroot, managed certificate lineage, no automatic vhost edits.
mi_c_hook_text() {
    MI_C_HOOK_TEXT=$'#!/bin/sh\n# Managed by mautic7-installer. Reload only for a managed lineage.\ncase "${RENEWED_LINEAGE:-}" in\n    /etc/letsencrypt/live/mautic-*) /usr/sbin/nginx -t && /usr/bin/systemctl reload nginx.service;;\nesac'
}
mi_c_cert_status() {
    local rec path resolved value
    mi_c_record_status c60.tls "$MI_C_TLS_TEXT"; rec=$?
    [[ $rec == 0 || $rec == 10 ]] && mi_safe_path "$MI_C_CERTDIR" && mi_safe_path "$MI_C_RENEWAL" || return 20
    if [[ ! -e $MI_C_CERTDIR && ! -e $MI_C_RENEWAL ]]; then return 10; fi
    [[ $rec == 0 && -d $MI_C_CERTDIR && -f $MI_C_RENEWAL ]] || { mi_error 'Unmanaged or partial certificate lineage'; return 20; }
    for path in cert.pem fullchain.pem privkey.pem; do
        [[ -L $MI_C_CERTDIR/$path ]] || return 20
        resolved=$(readlink -f -- "$MI_C_CERTDIR/$path") || return 20
        [[ $resolved == "$MI_C_CERT_ARCHIVE/"* ]] && mi_safe_path "$resolved" && [[ -f $resolved ]] || return 20
        if [[ $path == privkey.pem ]]; then [[ $(stat -c '%a:%h' -- "$resolved") == 600:1 ]] || return 20; fi
    done
    value=$(awk -F= '$1 ~ /^[[:space:]]*server[[:space:]]*$/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}' "$MI_C_RENEWAL") || return 20
    [[ $value == "$MI_C_ACME_SERVER" ]] || { mi_error 'Unexpected ACME server; no implicit staging/production switch'; return 20; }
    value=$(awk -F= '$1 ~ /^[[:space:]]*authenticator[[:space:]]*$/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}' "$MI_C_RENEWAL") || return 20
    [[ $value == webroot ]] || return 20
    awk -F= -v d="${MI_CONFIG[DOMAIN]}" -v p="$MI_C_ACME" '{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1);gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2);if ($1==d && $2==p) found=1} END{exit !found}' "$MI_C_RENEWAL" || return 20
    local cert_fp chain_fp
    cert_fp=$(openssl x509 -in "$MI_C_CERTDIR/cert.pem" -noout -fingerprint -sha256) || return 20
    chain_fp=$(openssl x509 -in "$MI_C_CERTDIR/fullchain.pem" -noout -fingerprint -sha256) || return 20
    [[ $cert_fp == "$chain_fp" ]] || return 20
    value=$(openssl x509 -in "$MI_C_CERTDIR/cert.pem" -noout -checkhost "${MI_CONFIG[DOMAIN]}") || return 20
    [[ $value == "Hostname ${MI_CONFIG[DOMAIN]} does match certificate" ]] || return 20
    openssl x509 -in "$MI_C_CERTDIR/cert.pem" -noout -checkend 86400 >/dev/null || return 10
}
mi_c_tls_curl_args() {
    local pin
    pin=$(openssl x509 -in "$MI_C_CERTDIR/cert.pem" -pubkey -noout | openssl pkey -pubin -outform DER | openssl dgst -sha256 -binary | openssl base64 -A) || return 1
    [[ $pin =~ ^[A-Za-z0-9+/]{43}=$ ]] || return 1
    MI_C_CURL_ARGS=(--pinnedpubkey "sha256//$pin")
    # The explicitly chosen staging CA is not trusted publicly. Even this
    # loopback probe requires the exact known public key and correct hostname.
    if [[ ${MI_CONFIG[TLS_MODE]} == staging ]]; then MI_C_CURL_ARGS+=(--insecure); fi
}
mi_c_tls_probe() {
    local output
    mi_c_tls_curl_args || return 1
    output=$(curl --noproxy '*' --silent --show-error --fail --connect-timeout 5 --max-time 10 \
        --resolve "${MI_CONFIG[DOMAIN]}:443:127.0.0.1" "${MI_C_CURL_ARGS[@]}" "https://${MI_CONFIG[DOMAIN]}/__mautic_installer_probe") || return 1
    [[ $output == "$MI_INSTANCE" ]]
}
mi_c_tls_verify() {
    [[ ${MI_CONFIG[TLS_MODE]} != disabled ]] || return 20
    mi_c_cert_status || return $?
    mi_c_web_texts && mi_c_hook_text || return 20
    mi_b_managed_status "$MI_C_HTTPS" "$MI_C_HTTPS_TEXT" || return $?
    mi_b_managed_status "$MI_C_HOOK" "$MI_C_HOOK_TEXT" || return $?
    [[ $(stat -c '%a' -- "$MI_C_HOOK") == 755 ]] || return 10
    mi_b_pkg certbot || return $?
    mi_b_service certbot.timer || return $?
    nginx -t || return 20
    mi_c_tls_probe || return 10
}
mi_c_tls_check() {
    [[ ${MI_CONFIG[TLS_MODE]} != disabled && -n $MI_C_ACME_EMAIL ]] || { mi_error 'TLS requires ACME_EMAIL or MAUTIC_ADMIN_EMAIL'; return 1; }
    mi_c_web_verify && mi_b_base_ready && mi_c_allow_missing mi_c_tls_verify || return 1
    getent ahosts "${MI_CONFIG[DOMAIN]}" >/dev/null || { mi_error 'Domain must resolve before ACME validation'; return 1; }
}
mi_c_tls_apply() (
    local rc created=no retry
    mi_c_web_texts && mi_c_hook_text || return 1
    # Verify existing configuration before issuing or renewing anything.
    mi_b_managed_status "$MI_C_HTTPS" "$MI_C_HTTPS_TEXT"; rc=$?; [[ $rc == 0 || $rc == 10 ]] || return 1
    mi_b_managed_status "$MI_C_HOOK" "$MI_C_HOOK_TEXT"; rc=$?; [[ $rc == 0 || $rc == 10 ]] || return 1
    if ! mi_b_pkg certbot; then mi_b_install certbot || return 1; fi
    mi_c_record c60.tls "$MI_C_TLS_TEXT" || return 1
    mi_c_cert_status; rc=$?
    case $rc in
        0) :;;
        10) certbot certonly --webroot --non-interactive --agree-tos --email "$MI_C_ACME_EMAIL" \
                --cert-name "$MI_C_CERTNAME" --server "$MI_C_ACME_SERVER" -w "$MI_C_ACME" \
                -d "${MI_CONFIG[DOMAIN]}" --keep-until-expiring || return 1;;
        *) return 1;;
    esac
    mi_c_cert_status || return 1
    mi_safe_path "$(dirname -- "$MI_C_HOOK")" && [[ -d $(dirname -- "$MI_C_HOOK") ]] && mi_b_write_managed "$MI_C_HOOK" "$MI_C_HOOK_TEXT" && chmod 755 -- "$MI_C_HOOK" || return 1
    mi_b_start certbot.timer || return 1
    if [[ ! -e $MI_C_HTTPS ]]; then
        mi_b_write_managed "$MI_C_HTTPS" "$MI_C_HTTPS_TEXT" || return 1
        created=yes
    fi
    if nginx -t && systemctl reload nginx.service; then
        for retry in {1..10}; do
            if mi_c_tls_verify; then return 0; fi
            sleep 1
        done
    fi
    if [[ $created == yes ]]; then mi_c_remove_created "$MI_C_HTTPS" || mi_error 'TLS vhost cleanup failed'; fi
    nginx -t && systemctl reload nginx.service || mi_error 'TLS vhost recovery requires manual review'
    return 1
)

# c70: use the CLI once and reconcile a verified initialization from saved intent.
mi_c_install_payload() {
    local db admin
    db=$(mi_c_db_secret) || return 1
    printf '{"db":"%s","user":"%s","db_password":"%s","url":"%s","admin":"%s","email":"%s"' \
        "$MI_C_DB" "$MI_C_USER" "$db" "$MI_C_URL" "${MI_CONFIG[MAUTIC_ADMIN_USERNAME]}" "$MI_C_ADMIN_EMAIL"
    if [[ $1 == install || $1 == verify-initial ]]; then
        admin=$(mi_secret_get "$MI_SECRETS_DIR" MAUTIC_ADMIN_PASSWORD) || return 1
        [[ $admin =~ ^[a-f0-9]{64}$ ]] || return 1
        printf ',"admin_password":"%s"' "$admin"
    fi
    printf '}\n'
}
mi_c_install_bridge() {
    mi_c_install_payload "$1" | mi_c_php "$MI_LIB_DIR/group-c-install.php" "$1" "$MI_APP_DIR"
}
mi_c_local_config_status() {
    local dir=$MI_APP_DIR/config file=$MI_APP_DIR/config/local.php uid gid mode links
    [[ -d $dir && ! -L $dir ]] || return 20
    [[ $(stat -c '%u:%g' -- "$dir") == "$MI_C_UID:$MI_C_GID" || $(stat -c '%u:%g' -- "$dir") == "0:$MI_C_GID" ]] || return 20
    [[ ! -L $file ]] || return 20
    [[ -e $file ]] || return 10
    [[ -f $file ]] || return 20
    read -r uid gid mode links < <(stat -c '%u %g %a %h' -- "$file") || return 20
    [[ $links == 1 && ( $uid == 0 || $uid == "$MI_C_UID" ) && $gid == "$MI_C_GID" ]] || return 20
    (( (8#$mode & 0022) == 0 )) || return 20
}
mi_c_install_postconditions() {
    mi_c_install_bridge verify-initial >/dev/null 2>&1 || { mi_error 'Initial config/schema/admin verification failed'; return 1; }
    mi_c_php "$MI_APP_DIR/bin/console" doctrine:migrations:up-to-date --env=prod --no-debug --no-interaction >/dev/null 2>&1 ||
        { mi_error 'Migration verification failed'; return 1; }
}
mi_c_install_verify() {
    local complete intent cfg
    MI_C_INSTALL_RECONCILE=no
    mi_c_identity_status && mi_c_db_inventory || return 20
    mi_c_record_status c70.complete "$MI_C_INSTALL_TEXT"; complete=$?
    mi_c_record_status c70.intent "$MI_C_INSTALL_TEXT"; intent=$?
    mi_c_local_config_status; cfg=$?
    [[ $complete == 0 || $complete == 10 ]] && [[ $intent == 0 || $intent == 10 ]] && [[ $cfg == 0 || $cfg == 10 ]] || return 20
    if [[ $complete == 10 ]]; then
        if [[ $MI_C_DB_TABLES == 0 && $cfg == 10 ]]; then return 10; fi
        if [[ $intent != 0 || $cfg != 0 || $MI_C_DB_TABLES -eq 0 ]] || ! mi_c_install_postconditions; then
            mi_error 'Partial/unmanaged Mautic initialization; do not rerun installer'
            return 20
        fi
        MI_C_INSTALL_RECONCILE=yes
        return 10
    fi
    [[ $intent == 0 && $cfg == 0 && $MI_C_DB_TABLES -gt 0 ]] && mi_c_install_bridge verify >/dev/null 2>&1 || return 20
}
mi_c_install_check() {
    [[ -n $MI_C_ADMIN_EMAIL ]] || { mi_error 'Set MAUTIC_ADMIN_EMAIL'; return 1; }
    mi_a_secrets_status && mi_c_db_verify && mi_c_deploy_verify && mi_c_web_verify || return 1
    if [[ ${MI_CONFIG[TLS_MODE]} != disabled ]]; then mi_c_tls_verify || return 1; fi
    mi_c_allow_missing mi_c_install_verify
}
mi_c_install_apply() {
    local rc
    mi_c_install_verify; rc=$?; [[ $rc == 10 ]] || return 1
    if [[ $MI_C_INSTALL_RECONCILE == yes ]]; then
        mi_c_record c70.complete "$MI_C_INSTALL_TEXT"
        return $?
    fi
    mi_c_archive permissions "$MI_APP_DIR" "$MI_C_UID" "$MI_C_GID" initial && \
        mi_c_record c70.intent "$MI_C_INSTALL_TEXT" || return 1
    # Suppress arbitrary application output; runtime logs remain private.
    if ! mi_c_install_bridge install >/dev/null 2>&1; then mi_error 'Mautic CLI installation failed; inspect private runtime logs; do not reset database'; return 1; fi
    mi_c_install_postconditions || return 1
    mi_c_record c70.complete "$MI_C_INSTALL_TEXT"
}

# c80: seal config, verify immutable code and enable the private login probe.
mi_c_login_probe() {
    local result
    result=$(curl --noproxy '*' --silent --show-error --fail --connect-timeout 5 --max-time 60 \
        --unix-socket "$MI_C_CONTROL/probe/http.sock" \
        --output /dev/null --write-out '%{http_code}' "http://${MI_CONFIG[DOMAIN]}/s/login") || return 1
    [[ $result == 200 ]]
}
mi_c_permissions_verify() {
    local rc
    mi_c_identity_status && mi_c_deploy_verify && mi_c_install_verify && mi_c_control_status || return 20
    mi_state_status "$MI_STATE_DIR" c80; rc=$?
    [[ $rc == 0 || $rc == 10 ]] || return 20
    mi_b_managed_status "$MI_C_CONTROL/ready" "$MI_C_READY_TEXT"; rc=$?
    case $rc in 10) return 10;; 0);; *) return 20;; esac
    mi_c_archive permissions "$MI_APP_DIR" "$MI_C_UID" "$MI_C_GID" sealed && mi_c_login_probe || return 20
}
mi_c_permissions_check() {
    mi_c_web_verify || return 1
    if [[ ${MI_CONFIG[TLS_MODE]} != disabled ]]; then mi_c_tls_verify || return 1; fi
    mi_c_allow_missing mi_c_permissions_verify
}
mi_c_permissions_apply() {
    mi_c_archive seal "$MI_APP_DIR" "$MI_C_UID" "$MI_C_GID" || return 1
    mi_b_write_managed "$MI_C_CONTROL/ready" "$MI_C_READY_TEXT" || return 1
    if ! mi_c_login_probe; then
        mi_c_remove_created "$MI_C_CONTROL/ready" || mi_error 'Could not close local web gate'
        mi_error 'Local login probe failed; public gate remains closed'
        return 1
    fi
    return 0
}
