#!/bin/bash
# Test two generated Nginx vhosts and real Unix access checks without
# modifying the host's Nginx service, accounts, or application directories.
set -euo pipefail
[[ $EUID == 0 ]] || exit 77
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source "$BASE/lib/module.sh"
source "$BASE/lib/group-c.sh"
T=$(mktemp -d /var/lib/mautic-web-test.XXXXXXXX)
cleanup() {
    if [[ -s $T/nginx.pid ]]; then nginx -p "$T" -c "$T/nginx.conf" -s stop || :; fi
    rm -rf -- "$T"
}
trap cleanup EXIT
chmod 755 "$T"
mkdir "$T/vhosts"
cp /etc/nginx/fastcgi_params "$T/fastcgi_params"
install -m 644 "$BASE/lib/group-c-web-guard.php" "$T/web-guard.php"
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
cat > "$T/nginx.conf" <<EOF
user www-data;
pid $T/nginx.pid;
error_log $T/error.log;
events {}
http {
    access_log off;
    include $T/vhosts/*.conf;
}
EOF
stage_host() {
    local instance=$1 domain=$2 account=$3
    MI_INSTANCE=$instance
    MI_CONFIG[DOMAIN]=$domain
    MI_CONFIG[TLS_MODE]=disabled
    MI_CONFIG[PHP_VERSION]=8.4
    MI_CONFIG[MAUTIC_VERSION]=7.0.0
    MI_CONFIG[ARTIFACT_SHA256]=fixture
    MI_CONFIG[MAUTIC_ADMIN_USERNAME]=admin
    mi_c_paths
    MI_APP_DIR=$T/$instance-app
    MI_C_CONTROL=$T/$instance-control
    MI_C_ROUTES=$T/$instance-routes
    MI_C_HTTP=$T/vhosts/mautic-installer-$instance.conf
    MI_C_HTTPS=$T/vhosts/mautic-installer-$instance-tls.conf
    MI_C_SOCKET=$T/$instance-fpm.sock
    mi_c_web_texts
    mi_c_hostname_available || return 1
    mkdir -m 755 "$MI_APP_DIR" "$MI_C_CONTROL"
    mkdir -m 700 "$MI_C_CONTROL/probe"
    printf '%s\n' "$instance" > "$MI_APP_DIR/robots.txt"
    install -o root -g root -m 644 /dev/null "$MI_C_CONTROL/ready"
    install -o root -g "$(id -g "$account")" -m 640 /dev/null "$MI_C_CONTROL/request.lock"
    printf '%s\n' "$MI_C_ROUTE_TEXT" > "$MI_C_ROUTES"
    sed -e "s/listen 80;/listen 127.0.0.1:$port;/" -e '/listen \[::\]:80;/d' \
        <<< "$MI_C_HTTP_TEXT" > "$MI_C_HTTP"
}
root_probe() {
    curl --noproxy '*' -fsS --max-time 5 --unix-socket "$T/$1-control/probe/http.sock" "http://$2/robots.txt"
}
stage_host first first.example nobody
first_sum=$(sha256sum "$MI_C_HTTP")
nginx -p "$T" -c "$T/nginx.conf"
[[ $(root_probe first first.example) == first ]]
if stage_host second first.example daemon; then exit 1; fi
[[ ! -e $MI_C_HTTP && $(sha256sum "$T/vhosts/mautic-installer-first.conf") == "$first_sum" ]]
[[ $(root_probe first first.example) == first ]]
stage_host second second.example daemon
nginx -p "$T" -c "$T/nginx.conf" -t
nginx -p "$T" -c "$T/nginx.conf" -s reload
ready=no
for attempt in {1..20}; do
    if [[ -S $T/second-control/probe/http.sock ]]; then ready=yes; break; fi
    sleep .1
done
[[ $ready == yes && $(root_probe first first.example) == first && $(root_probe second second.example) == second ]]
for identities in 'first first.example nobody daemon' 'second second.example daemon nobody'; do
    read -r instance domain runtime neighbor <<< "$identities"
    control=$T/$instance-control
    if runuser -u "$neighbor" -- curl --noproxy '*' -fsS --max-time 5 \
        --unix-socket "$control/probe/http.sock" "http://$domain/robots.txt"; then exit 1; fi
    status=$(runuser -u "$neighbor" -- curl --noproxy '*' -sS --max-time 5 -o /dev/null -w '%{http_code}' \
        --resolve "$domain:$port:127.0.0.1" "http://$domain:$port/robots.txt")
    [[ $status == 503 ]]
    mi_request_lock_status "$control/request.lock" "$(id -g "$runtime")"
    runuser -u "$runtime" -- test -r "$control/request.lock"
    if runuser -u "$neighbor" -- test -r "$control/request.lock"; then exit 1; fi
    mkdir "$T/$instance-handshake"
    chown "$runtime" "$T/$instance-handshake"
    runuser -u "$runtime" -- env MAUTIC_BACKUP_CONTROL="$control" php -r '
        require $argv[1];
        touch($argv[2]."/held");
        for ($attempt = 0; $attempt < 100; ++$attempt) {
            clearstatcache();
            if (is_file($argv[2]."/release")) {
                exit(0);
            }
            usleep(50000);
        }
        exit(1);
    ' "$T/web-guard.php" "$T/$instance-handshake" &
    holder=$!
    for attempt in {1..40}; do
        [[ ! -e $T/$instance-handshake/held ]] || break
        sleep .05
    done
    [[ -e $T/$instance-handshake/held ]]
    if flock -n -x "$control/request.lock" true; then exit 1; fi
    touch "$T/$instance-handshake/release"
    wait "$holder"
    flock -n -x "$control/request.lock" true
done
echo 'Two-instance Nginx and Unix access checks passed'
