#!/bin/bash
# Real archive/permission and mocked C-module transactions. No host provisioning.
set -u -o pipefail
[[ $EUID == 0 ]] || { echo 'Run as root in a disposable environment'; exit 77; }
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 1
T=$(mktemp -d /root/mautic-group-c.XXXXXXXX) || exit 1
trap 'rm -rf -- "$T"' EXIT
export PYTHONDONTWRITEBYTECODE=1
source "$BASE/lib/module.sh" || exit 1
source "$BASE/lib/group-c.sh" || exit 1
count=0
expect() {
    local want=$1 got; shift
    "$@" > "$T/output" 2>&1; got=$?
    if [[ $want != "$got" ]]; then cat "$T/output"; printf 'FAIL expected %s got %s: %s\n' "$want" "$got" "$*" >&2; exit 1; fi
    count=$((count+1))
}
assert() { expect 0 "$@"; }
mkdir -m 700 "$T/config" "$T/state" "$T/secrets" "$T/bin" || exit 1
MI_INSTANCE=demo; MI_CONFIG_FILE=$T/config/install.conf; MI_STATE_DIR=$T/state; MI_SECRETS_DIR=$T/secrets; MI_INSTANCE_DIR=$T/config; MI_APP_DIR=$T/app/demo
printf 'fixture composer phar\n' > "$T/composer.phar"
python3 - "$BASE" "$T/release.zip" <<'PY' || exit 1
import importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location('fixture', Path(sys.argv[1]) / 'tests/test-group-c-archive.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m); m.fixture(sys.argv[2])
PY
chash=$(sha256sum "$T/composer.phar"); ahash=$(sha256sum "$T/release.zip")
(umask 077; cat > "$MI_CONFIG_FILE" <<CONF
INSTANCE_ID=demo
DOMAIN=m.example.com
PHP_VERSION=8.5
MAUTIC_VERSION=7.2.4-security.1
ARTIFACT_URL=https://example.com/mautic.zip
ARTIFACT_SHA256=${ahash%% *}
COMPOSER_VERSION=2.10.2
COMPOSER_SHA256=${chash%% *}
MAUTIC_ADMIN_EMAIL=admin@example.com
TLS_MODE=production
CONF
) || exit 1
assert mi_config_load "$MI_CONFIG_FILE"
assert mi_config_validate demo
assert mi_c_paths
# All filesystem and command paths in this test point to the fixture.
MI_C_COMPOSER_DIR=$T/composer; MI_C_COMPOSER=$MI_C_COMPOSER_DIR/composer.phar
MI_C_PHP=/bin/true; MI_C_FPM=$T/bin/fpm
MI_C_HOME=$T/runtime/demo
MI_C_CONTROL=$T/control/demo; MI_C_ACME=$T/acme/demo
MI_C_ROUTES=$T/nginx/routes.conf; MI_C_HTTP=$T/nginx/http.conf; MI_C_HTTPS=$T/nginx/https.conf
MI_C_POOL=$T/fpm/pool.conf; MI_C_SOCKET=$T/fpm/socket
MI_C_CERTDIR=$T/letsencrypt/live/$MI_C_CERTNAME; MI_C_CERT_ARCHIVE=$T/letsencrypt/archive/$MI_C_CERTNAME
MI_C_RENEWAL=$T/letsencrypt/renewal/$MI_C_CERTNAME.conf; MI_C_HOOK=$T/letsencrypt/renewal-hooks/deploy/mautic-reload
MI_C_IDENTITY_TEXT="schema=1 instance=$MI_INSTANCE account=$MI_C_USER home=$MI_C_HOME"
MI_C_TLS_TEXT="schema=1 domain=${MI_CONFIG[DOMAIN]} mode=${MI_CONFIG[TLS_MODE]} webroot=$MI_C_ACME"
mkdir -p "$T/nginx" "$T/fpm" "$T/letsencrypt/renewal" "$T/letsencrypt/renewal-hooks/deploy" || exit 1
printf '#!/bin/sh\nexit 0\n' > "$MI_C_FPM"; chmod 755 "$MI_C_FPM"
# Mock all external provisioning/service/account/DB operations, not file safety.
mi_b_base_ready() { return 0; }; mi_b_php_verify() { return 0; }; mi_b_imap_verify() { return 0; }
mi_b_db_verify() { return 0; }; mi_b_nginx_verify() { return 0; }; mi_b_fpm_verify() { return 0; }
mi_b_service() { [[ ! -e $T/service-fail ]]; }
mi_b_pkg() { [[ $1 == certbot && -e $T/certbot-installed ]] || return 10; }
mi_b_install() { [[ $* == certbot ]] && touch "$T/certbot-installed"; }
mi_b_start() { [[ $* == certbot.timer ]]; }
mi_a_secrets_status() { return 0; }
mi_c_php_actual() { printf 8.5.0; }
mi_c_composer_version() { cmp -s "$1" "$T/composer.phar"; }
mi_c_fetch() { [[ ! -e $T/download-fail ]] || return 1; if [[ $1 == *composer.phar ]]; then cp "$T/composer.phar" "$2"; else cp "$T/release.zip" "$2"; fi; }
mi_c_composer_run() { printf '%s\n' "$*" >> "$T/composer-calls"; [[ ! -e $T/audit-fail ]]; }
getent() {
    case $1 in
        group) [[ -e $T/group ]] || return 2; printf '%s:x:987:\n' "$MI_C_USER";;
        passwd) [[ -e $T/user ]] || return 2; printf '%s:x:987:987::%s:/usr/sbin/nologin\n' "$MI_C_USER" "$MI_C_HOME";;
        shadow) [[ -e $T/user ]] || return 2; if [[ -e $T/unlocked ]]; then printf '%s:hash:1:0:99999:7:::\n' "$MI_C_USER"; else printf '%s:!:1:0:99999:7:::\n' "$MI_C_USER"; fi;;
        ahosts) printf '192.0.2.1 STREAM fixture\n';;
        *) return 2;;
    esac
}
groupadd() { [[ $* == "--system $MI_C_USER" ]] && touch "$T/group"; }
useradd() { [[ ${!#} == "$MI_C_USER" ]] && touch "$T/user"; }
id() { [[ $* == "-G $MI_C_USER" ]] && printf 987; }
mi_c_as_user() {
    case $1 in
        test|stat) "$@";;
        mkdir) command mkdir "${@:2}" && chown 987:987 "${!#}";;
        *) return 1;;
    esac
}
# c10
assert mi_c_composer_check
expect 10 mi_c_composer_verify
saved=${MI_CONFIG[COMPOSER_SHA256]}; MI_CONFIG[COMPOSER_SHA256]=$(printf 'a%.0s' {1..64})
expect 1 mi_c_composer_apply
assert test ! -e "$MI_C_COMPOSER"
MI_CONFIG[COMPOSER_SHA256]=$saved
assert mi_c_composer_apply
assert mi_c_composer_verify
printf 'tamper' >> "$MI_C_COMPOSER"; expect 20 mi_c_composer_verify
cp "$T/composer.phar" "$MI_C_COMPOSER"; assert mi_c_composer_verify
# c20
expect 10 mi_c_user_verify
touch "$T/group"; expect 20 mi_c_user_verify; rm "$T/group"
assert mi_c_record c20.identity "$MI_C_IDENTITY_TEXT"
touch "$T/group"; expect 10 mi_c_user_verify
assert mi_c_user_apply
assert mi_c_user_verify
touch "$T/unlocked"; expect 20 mi_c_user_verify; rm "$T/unlocked"
assert mi_c_user_verify
# c30
assert mi_secret_generate "$MI_SECRETS_DIR" DB_PASSWORD 32
assert mi_secret_generate "$MI_SECRETS_DIR" MAUTIC_ADMIN_PASSWORD 32
mi_c_sql_root() {
    local q db=0 user=0 other=0 tables=0
    q=$(cat) || return 1
    [[ ! -e $T/db ]] || db=1; [[ ! -e $T/dbuser ]] || user=1; other=$user
    [[ ! -e $T/otherhost ]] || other=$((user+1)); [[ ! -e $T/tables ]] || tables=4
    case $q in
        'SELECT (SELECT COUNT(*)'*) printf '%s\t%s\t%s\t%s\n' "$db" "$user" "$other" "$tables";;
        'SELECT DEFAULT_CHARACTER_SET_NAME'*) printf 'utf8mb4\tutf8mb4_unicode_ci\n';;
        'SHOW GRANTS'*)
            [[ -e $T/dbuser ]] || return 1
            printf 'GRANT USAGE ON *.* TO `%s`@`localhost` IDENTIFIED BY PASSWORD '\''*AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'\''\n' "$MI_C_USER"
            if [[ -e $T/grant ]]; then printf 'GRANT ALL PRIVILEGES ON `%s`.* TO `%s`@`localhost`\n' "$MI_C_DB" "$MI_C_USER"; fi
            if [[ -e $T/badgrant ]]; then printf 'GRANT SELECT ON *.* TO `%s`@`localhost`\n' "$MI_C_USER"; fi;;
        'CREATE DATABASE '*) touch "$T/db";;
        'CREATE USER '*) touch "$T/dbuser";;
        'GRANT ALL PRIVILEGES '*) touch "$T/grant";;
        *) return 1;;
    esac
}
mi_c_db_auth() { [[ -e $T/dbuser && ! -e $T/authfail ]] && { [[ $1 == db-auth-only ]] || [[ -e $T/db && -e $T/grant ]]; }; }
expect 10 mi_c_db_verify
touch "$T/db"; expect 20 mi_c_db_verify; rm "$T/db"
assert mi_c_record c30.database "$MI_C_DB_TEXT"
touch "$T/db"; expect 10 mi_c_db_verify
assert mi_c_db_apply
assert mi_c_db_verify
touch "$T/badgrant"; expect 20 mi_c_db_verify; rm "$T/badgrant"
touch "$T/otherhost"; expect 20 mi_c_db_verify; rm "$T/otherhost"
touch "$T/authfail"; expect 20 mi_c_db_verify; rm "$T/authfail"
assert mi_c_db_verify
# c40
expect 10 mi_c_deploy_verify
saved=${MI_CONFIG[ARTIFACT_SHA256]}; MI_CONFIG[ARTIFACT_SHA256]=$(printf 'b%.0s' {1..64})
expect 1 mi_c_deploy_apply; assert test ! -e "$MI_APP_DIR"
MI_CONFIG[ARTIFACT_SHA256]=$saved
touch "$T/audit-fail"; expect 1 mi_c_deploy_apply; assert test ! -e "$MI_APP_DIR"; rm "$T/audit-fail"
assert mi_c_deploy_apply
assert mi_c_deploy_verify
assert grep -q 'audit --locked --no-dev' "$T/composer-calls"
assert grep -q 'check-platform-reqs --no-dev' "$T/composer-calls"
printf tamper >> "$MI_APP_DIR/index.php"; expect 20 mi_c_deploy_verify
printf "<?php echo 'fixture';" > "$MI_APP_DIR/index.php"; assert mi_c_deploy_verify
# c50
nginx() { [[ $* == -t && ! -e $T/nginx-fail ]]; }
systemctl() {
    [[ $1 == reload && ! -e $T/reload-fail ]] || return 1
    touch "$T/reloaded"
    if [[ $2 == nginx.service && -d $MI_C_CONTROL/probe && ! -S $MI_C_CONTROL/probe/http.sock ]]; then
        python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' \
            "$MI_C_CONTROL/probe/http.sock"
    fi
}
sleep() { :; }
mi_c_http_probe() { [[ ! -e $T/probe-fail ]]; }
python3 - "$MI_C_SOCKET" <<'PY' || exit 1
import socket, sys, os, pwd, grp
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()
os.chown(sys.argv[1], pwd.getpwnam('www-data').pw_uid, grp.getgrnam('www-data').gr_gid); os.chmod(sys.argv[1], 0o660)
PY
expect 10 mi_c_web_verify
printf 'server {\n    server_name M.EXAMPLE.COM.;\n}\n' > "$T/nginx/mautic-installer-neighbor.conf"
expect 1 mi_c_web_apply
assert test ! -e "$MI_C_HTTP"
assert test ! -e "$T/reloaded"
assert grep -Fq 'M.EXAMPLE.COM.' "$T/nginx/mautic-installer-neighbor.conf"
rm -- "$T/nginx/mautic-installer-neighbor.conf"
touch "$T/nginx-fail"; expect 1 mi_c_web_apply; assert test ! -e "$MI_C_HTTP"; assert test ! -e "$MI_C_POOL"; rm "$T/nginx-fail"
assert mi_c_web_apply
assert mi_c_web_verify
assert mi_private_dir "$MI_C_CONTROL/probe"
assert mi_request_lock_status "$MI_C_CONTROL/request.lock" "$MI_C_GID"
printf '\n# foreign\n' >> "$MI_C_HTTP"; expect 20 mi_c_web_verify
mi_c_web_texts; printf '%s\n' "$MI_C_HTTP_TEXT" > "$MI_C_HTTP"; assert mi_c_web_verify
assert grep -Fq 'location = /index.php' "$MI_C_ROUTES"
assert grep -Fq 'location ~* \.php(?:/|$) { return 404; }' "$MI_C_ROUTES"
# c60: test real self-signed fixture lineage and pin; only ACME request/probe mocked.
certbot() {
    mkdir -p "$MI_C_CERTDIR" "$MI_C_CERT_ARCHIVE" || return 1
    openssl req -x509 -newkey rsa:2048 -nodes -days 3 -subj "/CN=${MI_CONFIG[DOMAIN]}" \
        -addext "subjectAltName=DNS:${MI_CONFIG[DOMAIN]}" -keyout "$MI_C_CERT_ARCHIVE/privkey1.pem" -out "$MI_C_CERT_ARCHIVE/cert1.pem" >/dev/null 2>&1 || return 1
    chmod 600 "$MI_C_CERT_ARCHIVE/privkey1.pem"
    cp "$MI_C_CERT_ARCHIVE/cert1.pem" "$MI_C_CERT_ARCHIVE/fullchain1.pem"
    ln -s "$MI_C_CERT_ARCHIVE/cert1.pem" "$MI_C_CERTDIR/cert.pem" && ln -s "$MI_C_CERT_ARCHIVE/fullchain1.pem" "$MI_C_CERTDIR/fullchain.pem" && ln -s "$MI_C_CERT_ARCHIVE/privkey1.pem" "$MI_C_CERTDIR/privkey.pem" || return 1
    printf 'server = %s\nauthenticator = webroot\n[[webroot_map]]\n%s = %s\n' "$MI_C_ACME_SERVER" "${MI_CONFIG[DOMAIN]}" "$MI_C_ACME" > "$MI_C_RENEWAL"
}
mi_c_tls_probe() { mi_c_tls_curl_args; }
expect 10 mi_c_tls_verify
assert mi_c_tls_apply
assert mi_c_tls_verify
assert mi_c_tls_curl_args
[[ ${#MI_C_CURL_ARGS[@]} == 2 ]] || exit 1; count=$((count+1))
saved=$MI_C_ACME_SERVER; MI_C_ACME_SERVER=https://wrong.example/directory; expect 20 mi_c_cert_status; MI_C_ACME_SERVER=$saved
saved=${MI_CONFIG[DOMAIN]}; MI_CONFIG[DOMAIN]=wrong.example.com; expect 20 mi_c_cert_status; MI_CONFIG[DOMAIN]=$saved
assert mi_c_cert_status
# Validate actual generated Nginx HTTP and HTTPS syntax if nginx is installed.
if [[ -x /usr/sbin/nginx && -f /etc/nginx/fastcgi_params ]]; then
    cp /etc/nginx/fastcgi_params "$T/nginx/fastcgi_params" || exit 1
    cat > "$T/nginx/nginx.conf" <<CONF
pid $T/nginx/nginx.pid;
error_log stderr;
events {}
http { include $MI_C_HTTP; include $MI_C_HTTPS; }
CONF
    assert /usr/sbin/nginx -t -p "$T/nginx/" -c "$T/nginx/nginx.conf"
else
    echo 'SKIP actual Nginx syntax check (binary/config absent)'
fi
# c70: inspect actual stdin payload, then mock Mautic execution/DB schema.
assert mi_c_install_payload install
mi_c_install_payload verify > "$T/payload" || exit 1
expect 1 grep -q 'admin_password' "$T/payload"
mi_c_install_bridge() {
    case $1 in
        install)
            printf '<?php // fixture\n' > "$MI_APP_DIR/config/local.php" || return 1
            chmod 600 "$MI_APP_DIR/config/local.php" && chown 987:987 "$MI_APP_DIR/config/local.php" && touch "$T/tables" || return 1
            printf 'install\n' >> "$T/install-calls" || return 1
            if [[ -e $T/block-completion ]]; then mkdir "$MI_STATE_DIR/c70.complete" || return 1; fi
            [[ ! -e $T/install-fail ]];;
        verify|verify-initial) [[ -e $T/tables && -f $MI_APP_DIR/config/local.php && ! -e $T/verify-fail ]];;
        *) return 1;;
    esac
}
mi_c_php() { [[ ! -e $T/migration-fail ]]; }
expect 10 mi_c_install_verify
# An untracked partial schema is rejected without any automatic cleanup.
touch "$T/tables"; expect 20 mi_c_install_verify; rm "$T/tables"
touch "$T/block-completion"; expect 1 mi_c_install_apply
rm "$T/block-completion"; rmdir "$MI_STATE_DIR/c70.complete"
before=$(sha256sum "$MI_APP_DIR/config/local.php")
expect 10 mi_c_install_verify
assert test ! -e "$MI_STATE_DIR/c70.complete"
touch "$T/migration-fail"; expect 20 mi_c_install_verify; rm "$T/migration-fail"
mv "$MI_STATE_DIR/c70.intent" "$T/c70.intent"; expect 20 mi_c_install_verify
mv "$T/c70.intent" "$MI_STATE_DIR/c70.intent"
assert mi_c_install_apply
assert test "$(wc -l < "$T/install-calls")" -eq 1
assert test "$(sha256sum "$MI_APP_DIR/config/local.php")" = "$before"
assert mi_c_install_verify
assert test -f "$MI_STATE_DIR/c70.complete"
touch "$T/verify-fail"; expect 20 mi_c_install_verify; rm "$T/verify-fail"
# c80: seal real fixture, fail closed if login unavailable, safe retry.
mi_c_login_probe() { [[ ! -e $T/login-fail ]]; }
expect 10 mi_c_permissions_verify
touch "$T/login-fail"; expect 1 mi_c_permissions_apply; assert test ! -e "$MI_C_CONTROL/ready"; rm "$T/login-fail"
assert mi_c_permissions_apply
assert mi_c_permissions_verify
assert test ! -e "$MI_C_CONTROL/live"
[[ $(stat -c '%u:%g:%a' "$MI_APP_DIR/config/local.php") == 0:987:640 ]] || exit 1; count=$((count+1))
chmod 666 "$MI_APP_DIR/config/local.php"; expect 20 mi_c_permissions_verify; chmod 640 "$MI_APP_DIR/config/local.php"
assert mi_c_permissions_verify
assert mi_b_write_managed "$MI_C_CONTROL/live" "schema=1 instance=$MI_INSTANCE live=yes"
assert mi_state_mark_verified "$MI_STATE_DIR" f40
assert test ! -e "$MI_STATE_DIR/c80.verified"
assert mi_c_web_verify
assert mi_c_permissions_verify
touch "$T/login-fail"; expect 20 mi_c_permissions_verify; rm "$T/login-fail"
assert mi_state_mark_verified "$MI_STATE_DIR" c80
printf 'malformed\n' > "$MI_STATE_DIR/c80.verified"
expect 20 mi_c_permissions_verify
assert mi_b_managed_status "$MI_C_CONTROL/live" "schema=1 instance=$MI_INSTANCE live=yes"
printf 'Group C Bash: %s checks passed\n' "$count"
python3 "$BASE/tests/test-group-c-archive.py" || exit 1
if command -v php >/dev/null; then
    php -l "$BASE/lib/group-c-install.php" || exit 1
    mkdir -p "$T/php-fixture/vendor" "$T/php-fixture/app" || exit 1
    cat > "$T/php-fixture/vendor/autoload.php" <<'PHP'
<?php
namespace Symfony\Component\Console\Input {
    class ArrayInput {
        public function __construct(public array $args) {}
        public function setInteractive($value) {}
    }
}
namespace Symfony\Component\Console\Output {
    class BufferedOutput { public string $text = ''; public function fetch() { return $this->text; } }
}
PHP
    cat > "$T/php-fixture/app/console-application.php" <<'PHP'
<?php
return new class {
    public function setAutoExit($value) {}
    public function run($input, $output) {
        $a = $input->args;
        if ($a['command'] !== 'mautic:install' || $a['--db_password'] !== str_repeat('a',64)
            || $a['--admin_password'] !== str_repeat('b',64) || $a['--db_backup_tables'] !== 'false'
            || str_contains(file_get_contents('/proc/self/cmdline'), str_repeat('b',64))) { return 1; }
        if (!is_file('fail')) { $output->text = 'Install complete'; }
        return 0;
    }
};
PHP
    printf '{"db":"m7%024d","user":"m7%024d","db_password":"%s","url":"https://m.example.com","admin":"admin","email":"admin@example.com","admin_password":"%s"}\n' 0 0 "$(printf 'a%.0s' {1..64})" "$(printf 'b%.0s' {1..64})" > "$T/php-input"
    php "$BASE/lib/group-c-install.php" install "$T/php-fixture" < "$T/php-input" || exit 1
    touch "$T/php-fixture/fail"
    php "$BASE/lib/group-c-install.php" install "$T/php-fixture" < "$T/php-input" > "$T/php-result" 2>&1; [[ $? == 1 ]] || exit 1
    echo 'Group C PHP bridge: 2 behavioral checks passed (fixture)' 
else
    echo 'SKIP PHP bridge syntax check (PHP CLI absent)'
fi
