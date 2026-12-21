#!/bin/bash
# Exercise Group D configuration orchestration with local doubles.
set -euo pipefail
trap 'echo "Group D configuration test failed at line $LINENO" >&2' ERR
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
export MI_LIB_DIR=$BASE/lib
source "$BASE/lib/module.sh"
source "$BASE/lib/group-d.sh"
MI_APP_DIR=$T/app
MI_D_CONFIG=$MI_APP_DIR/config/local.php
MI_D_CONFIG_TOOL=$BASE/lib/group-d-config.php
MI_D_PAYLOAD_TOOL=$BASE/lib/group-d-payload.py
MI_C_PHP=$T/php-lint
MI_C_GID=$(id -g)
MI_SECRETS_DIR=$T/secrets
declare -A MI_CONFIG=([ENABLE_SES]=yes [ENABLE_SNS]=yes [SES_REGION]=eu-central-1 [SES_RATE_LIMIT]=12)
mkdir -p "$MI_APP_DIR/config" "$MI_SECRETS_DIR"
printf '{}\n' > "$MI_D_CONFIG"
printf '%s\n' 'TESTACCESS' > "$MI_SECRETS_DIR/SES_ACCESS_KEY_ID"
printf '%s\n' 'fixture/secret+value' > "$MI_SECRETS_DIR/SES_SECRET_ACCESS_KEY"
printf '%s\n' 'arn:aws:sns:eu-central-1:123456789012:fixture' > "$MI_SECRETS_DIR/SNS_TOPIC_ARN"
cat > "$MI_C_PHP" <<'EOF'
#!/bin/bash
[[ $1 == -l && -f $2 && ${FAIL_LINT:-no} != yes ]]
EOF
chmod +x "$MI_C_PHP"
cat > "$T/bridge.py" <<'EOF'
import json
import os
import sys
from pathlib import Path

mode, path = sys.argv[1:]
if os.environ.get("FAIL_RENDER") == "yes" and mode == "render":
    sys.exit(2)
current = json.loads(Path(path).read_text())
changes = json.load(sys.stdin)
if mode == "inspect":
    sys.exit(0 if all(current.get(k) == v for k, v in changes.items()) else 10)
current.update(changes)
print(json.dumps(current))
EOF
mi_c_php() {
    if [[ $1 == "$MI_D_CONFIG_TOOL" ]]; then
        python3 "$T/bridge.py" "$2" "$3"
    else
        [[ $1 == "$MI_APP_DIR/bin/console" ]] || return 1
        printf '%s\n' "$2" >> "$T/cli"
        # Application output must not leak into installer output.
        echo 'fixture/secret+value'
        [[ ${FAIL_CLI:-no} != yes ]]
    fi
}
mi_secret_get() { cat -- "$1/$2"; }
mi_d_plugins_verify() { return 0; }
# Ownership is enforced by the real installer; this fixture need not run as root.
chown() { return 0; }
expect_status() {
    local expected=$1 actual
    shift
    if "$@" > "$T/output" 2>&1; then actual=0; else actual=$?; fi
    [[ $actual == "$expected" ]] || { echo "Expected $expected, got $actual: $*" >&2; exit 1; }
    if grep -Fq 'fixture/secret+value' "$T/output"; then
        echo 'Secret leaked to installer output' >&2; exit 1
    fi
}
expect_status 10 mi_d_queue_verify
expect_status 0 mi_d_queue_apply
expect_status 0 mi_d_queue_verify
expect_status 0 mi_d_queue_apply
[[ $(wc -l < "$T/cli") == 1 ]]
expect_status 0 mi_d_ses_apply
expect_status 0 mi_d_ses_verify
expect_status 0 mi_d_sns_apply
expect_status 0 mi_d_sns_verify
python3 - "$MI_D_CONFIG" <<'EOF'
import json
import sys
from pathlib import Path
config = json.loads(Path(sys.argv[1]).read_text())
assert config["messenger_dsn_email"] == "filesystem://default/email"
assert "fixture%2Fsecret%2Bvalue" in config["mailer_dsn"]
assert "ratelimit=12" in config["mailer_dsn"]
assert config["amazon_ses_sns_topic_arns"] == ["arn:aws:sns:eu-central-1:123456789012:fixture"]
EOF
# Failed rendering or linting must leave the previous configuration untouched.
printf '{}\n' > "$MI_D_CONFIG"
FAIL_RENDER=yes expect_status 1 mi_d_queue_apply
[[ $(cat "$MI_D_CONFIG") == '{}' ]]
FAIL_LINT=yes expect_status 1 mi_d_queue_apply
[[ $(cat "$MI_D_CONFIG") == '{}' ]]
# A failed cache clear must be retried on the next apply.
FAIL_CLI=yes expect_status 1 mi_d_queue_apply
[[ $(cat "$MI_D_CONFIG") == '{}' ]]
expect_status 0 mi_d_queue_apply
expect_status 0 mi_d_queue_verify
[[ $(wc -l < "$T/cli") == 5 ]]
rm -- "$MI_SECRETS_DIR/SES_SECRET_ACCESS_KEY"
expect_status 1 mi_d_ses_check
MI_CONFIG[ENABLE_SES]=no
MI_CONFIG[ENABLE_SNS]=no
expect_status 20 mi_d_ses_verify
expect_status 20 mi_d_sns_verify
[[ -z $(find "$MI_APP_DIR/config" -name '.mi-*' -print) ]]
echo 'Group D configuration scenarios passed'
