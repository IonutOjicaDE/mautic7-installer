# Common Bash library (v0.5.0 project)

Source `lib/module.sh` from executable modules; it imports the other libraries. Bash 5.2+, root, GNU coreutils, util-linux (`flock`), OpenSSL and zoneinfo are expected. Source only trusted root-controlled code in production. No provisioning happens on import.

## Interfaces

| File | Public functions |
|---|---|
| common.sh | `mi_error MESSAGE`, `mi_require_root`, `mi_require_commands COMMAND...`, `mi_valid_instance ID`, `mi_valid_module ID`, `mi_safe_path PATH`, `mi_private_dir PATH`, `mi_private_file PATH`, `mi_ensure_private_dir PATH`, `mi_atomic_write FILE` (stdin), `mi_lock_acquire`, `mi_lock_release` |
| logging.sh | `mi_log_init FILE`, `mi_log_register_secret VALUE`, `mi_log LEVEL MESSAGE` |
| config.sh | `mi_config_load FILE`, `mi_config_validate ID`; result `MI_CONFIG[KEY]` |
| state.sh | `mi_state_init DIR`, `mi_state_mark_verified DIR ID`, `mi_state_status DIR ID`, `mi_state_invalidate DIR ID` |
| secrets.sh | `mi_secret_generate DIR NAME [BYTES]`, `mi_secret_create DIR NAME` (stdin), `mi_secret_get DIR NAME` (stdout) |
| module.sh | `mi_module_main ID "$@"` |
| group-a.sh | Internal group-A host/config/secret checks; see `docs/MODULES.md` |
| group-b.sh | Internal host package/service, SSH/UFW, MariaDB, Sury/PHP/IMAP and FPM policy helpers; see `docs/MODULES.md` |
| group-c.sh | Instance identity, DB, pinned Composer, full ZIP, web/TLS and CLI initialization; `mi_c_paths` derives deterministic names/paths; internal helpers described in group C policy |
| group-c-archive.py | Internal Python stdlib ZIP/manifest/permission helper; no execution of archive code |
| group-c-install.php | Internal unprivileged PHP bridge for stdin-only CLI credentials and PDO/config probes |

`MI_CONFIG` contains literal non-secret data. The example is an evolving schema; extend the allowlist and validators when module-specific contracts are approved. Group B adds `SSH_KEY_ACCESS_CONFIRMED` (default no) and `SURY_KEYRING_SHA256` (initial keyring trust). Do not source config or build shell command strings from values. `BACKUP_TARGET` accepts only `local` for now; offsite backup is an open design requirement, not implemented. Group C adds Composer version/hash pins and administrator/ACME email settings. Empty values are not defaulted except ACME email fallback. Use private files with mode 0600 and immediate parent 0700, root-owned, no symlinks or writable ancestors. Keep configuration out of the web root and Git. The example contains intentionally invalid artifact placeholders.

## Module skeleton

```bash
#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
check() { return 0; }   # Validate real prerequisites, no mutations.
apply() { return 1; }   # Replace with actual work; propagate every error.
verify() { return 10; } # Inspect real desired state, no mutations.
mi_module_main b50 "$@"
```

Call `bash modules/b50-install-nginx.sh apply --config /etc/mautic-installer/instances/demo/install.conf --instance demo`. `check` and `verify` are read-only and do not create state, logs or locks. `apply` acquires the host-wide lock, validates config, checks prerequisites, verifies existing state, applies only when necessary, verifies again and atomically records successful verification. All hooks run inside an isolated dispatcher subshell with `nounset` and `pipefail`; **check every mandatory command explicitly** (e.g. `cmd || return 1`). `errexit` is deliberately not relied upon. Avoid hook variable names used by the dispatcher or use local variables. The installer will hold the same lock across the entire mutating run, using the inherited open descriptor `MI_LOCK_FD`; do not explicitly unlock it in children. Read-only calls may observe concurrent changes; orchestrator revalidates under the lock before mutation.

| Status | Meaning |
|---|---|
| 0 | success / satisfied |
| 2 | invalid invocation or configuration |
| 10 | verify: desired state not satisfied; state: marker absent |
| 20 | apply/verify infrastructure, prerequisite, operation or verification error; state: invalid marker |

`check` propagates its own nonzero code. Markers in `MI_STATE_DIR` record past verification, not proof of present health. The orchestrator checks drift on resume and enforces module dependencies, feature gates and explicit manifest order. Atomic rename protects against partial writes, not sudden power loss; live verification remains authoritative. Never write state/secrets concurrently outside the installation lock.

Module paths: `MI_INSTANCE`, `MI_CONFIG_FILE`, `MI_INSTANCE_DIR`, `MI_SECRETS_DIR`, `MI_STATE_DIR`, `MI_LOG_DIR`, `MI_APP_DIR`, `MI_BACKUP_DIR`. Paths are derived from a validated instance ID. Runtime users must not receive the administrative secret directory. Secret functions preserve existing values, reject unsafe paths and use cryptographic randomness; they do not print generated secrets unless explicitly retrieved. Disable xtrace before handling values. Log only selected non-sensitive messages; literal redaction of registered values is a secondary safeguard, not a sanitizer for arbitrary command output, encoded values or partial secrets. Do not pass passwords on command lines where alternatives exist. Password email remains an optional later feature; no mail sender or encryption mechanism is implemented here.

## Tests

```bash
for f in lib/*.sh tests/*.sh; do bash -n "$f" || exit; done
bash tests/smoke.sh  # root in disposable environment; isolated /root temp directory
bash tests/test-group-b.sh  # mocked external mutations; isolated fixture
bash tests/test-group-c.sh  # real archive/permissions, mocked provisioning
```

The smoke suite uses a fake module and isolated paths; it does not provision a server. It validates parser, permission checks, state, secrets, log redaction, lock contention/inheritance, failure and rerun behavior. ShellCheck and Bats integration and Debian 13 VM verification remain pending.
