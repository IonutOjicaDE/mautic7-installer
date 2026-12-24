#!/bin/bash
# Exercise publication and recovery with a local Git repository, without network.
set -u -o pipefail
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 1
T=$(mktemp -d) || exit 1
trap 'rm -rf -- "$T"' EXIT
source "$BASE/lib/module.sh" || exit 1
source "$BASE/lib/group-d.sh" || exit 1
MI_APP_DIR=$T/app
MI_STATE_DIR=$T/state
MI_INSTANCE=demo
MI_D_PLUGIN_TOOL=$BASE/lib/group-d-plugin.py
mkdir -p "$MI_APP_DIR/plugins" "$MI_STATE_DIR" "$T/pinned/Config" || exit 1
printf "'version' => '1.1.0'\n" > "$T/pinned/Config/config.php"
printf '{}\n' > "$T/pinned/composer.json"
command git -C "$T/pinned" init -q && \
    command git -C "$T/pinned" -c core.autocrlf=false add . && \
    command git -C "$T/pinned" -c user.name=Fixture -c user.email=fixture@example.com commit -qm fixture || exit 1
commit=$(command git -C "$T/pinned" rev-parse HEAD) || exit 1
dest=$MI_APP_DIR/plugins/QueueBundle

# Test doubles keep the state and archive behavior local.
mi_safe_path() { [[ $1 == "$T/"* && ! -L $1 ]]; }
mi_private_file() { [[ -f $1 && ! -L $1 ]]; }
mi_install_session_status() { return 0; }
mi_install_live_exists() { [[ ${LIVE:-no} == yes ]]; }
mi_d_digest() { [[ -f $1/Config/config.php ]] && sha256sum "$1/Config/config.php" | cut -d ' ' -f 1; }
mi_d_compatibility() { [[ -f $2/composer.json && ${FAIL_COMPATIBILITY:-no} != yes ]]; }
mi_d_py() {
    case $1 in
        extract) tar -xf - -C "$2";;
        bundle) python3 "$BASE/lib/group-d-plugin.py" "$@";;
        *) return 1;;
    esac
}
mi_c_record_status() {
    local file=$MI_STATE_DIR/$1
    [[ -e $file ]] || return 10
    cmp -s "$file" <(printf '%s\n' "$2") || return 20
}
mi_c_record() {
    [[ ${FAIL_RECORD:-} != "$1" ]] || return 1
    mi_c_record_status "$1" "$2"
    local rc=$?
    case $rc in
        0) return 0;;
        10) printf '%s\n' "$2" > "$MI_STATE_DIR/$1";;
        *) return 1;;
    esac
}
git() {
    case "$*" in
        *" fetch "*)
            [[ ${FAIL_FETCH:-} != yes ]] || return 1
            printf 'fetch\n' >> "$T/fetches"
            command git -C "$2" -c protocol.file.allow=always fetch --quiet "$T/pinned" "$commit";;
        *) command git "$@";;
    esac
}
install_fixture() {
    mi_d_install_one filesystem-queue example/repo "$commit" QueueBundle 1.1.0
}
verify_fixture() {
    mi_d_source_verify filesystem-queue "$commit" "$dest" 1.1.0
}
expect_status() {
    local expected=$1 actual
    shift
    "$@"; actual=$?
    [[ $actual == "$expected" ]] || { printf 'Expected %s, got %s\n' "$expected" "$actual" >&2; exit 1; }
}
case ${1:-} in
    fresh)
        expect_status 10 verify_fixture
        FAIL_COMPATIBILITY=yes expect_status 1 install_fixture
        [[ ! -e $dest && ! -e $MI_STATE_DIR/d20-filesystem-queue ]] || exit 1
        : > "$T/fetches"
        expect_status 0 install_fixture
        expect_status 0 verify_fixture
        FAIL_COMPATIBILITY=yes expect_status 1 install_fixture
        expect_status 0 install_fixture
        [[ $(wc -l < "$T/fetches") == 1 ]] || exit 1
        ;;
    interrupted)
        FAIL_RECORD=d20-filesystem-queue-digest
        expect_status 1 install_fixture
        [[ -d $dest ]] || exit 1
        expect_status 10 verify_fixture
        unset FAIL_RECORD
        expect_status 0 install_fixture
        expect_status 0 verify_fixture
        [[ $(wc -l < "$T/fetches") == 2 ]] || exit 1
        ;;
    partial-record)
        FAIL_RECORD=d20-filesystem-queue
        expect_status 1 install_fixture
        expect_status 10 verify_fixture
        unset FAIL_RECORD
        expect_status 0 install_fixture
        expect_status 0 verify_fixture
        ;;
    missing-after-removal)
        expect_status 0 install_fixture
        mv -- "$dest" "$T/removed" || exit 1
        expect_status 10 verify_fixture
        expect_status 0 install_fixture
        expect_status 0 verify_fixture
        ;;
    recorded-drift)
        expect_status 0 install_fixture
        printf 'modified\n' >> "$dest/Config/config.php"
        expect_status 20 verify_fixture
        expect_status 1 install_fixture
        grep -q modified "$dest/Config/config.php" || exit 1
        ;;
    tampered)
        FAIL_RECORD=d20-filesystem-queue-digest
        expect_status 1 install_fixture
        unset FAIL_RECORD
        printf 'modified\n' >> "$dest/Config/config.php"
        LIVE=yes
        expect_status 1 install_fixture
        grep -q modified "$dest/Config/config.php" || exit 1
        unset LIVE
        expect_status 0 install_fixture
        ! grep -q modified "$dest/Config/config.php" || exit 1
        expect_status 0 verify_fixture
        ;;
    fetch-failure)
        FAIL_RECORD=d20-filesystem-queue-digest
        expect_status 1 install_fixture
        unset FAIL_RECORD
        FAIL_FETCH=yes
        expect_status 1 install_fixture
        [[ -d $dest && ! -e $MI_STATE_DIR/d20-filesystem-queue ]] || exit 1
        ;;
    *) exit 2;;
esac
