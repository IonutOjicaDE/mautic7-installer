# Cross-module audit: mautic7-installer 0.8.1 — Stage 1

**Scope:** Only the user-uploaded `mautic7-installer-0.8.1.zip`. No GitHub, external sources, or previous chat archives were used. Findings reference paths/line numbers inside this ZIP. This is a source/isolated-test audit, **not** a production or end-to-end certification. No project source files were modified.

## Release decision

**BLOCK production provisioning pending the P0 fix and review of P1 recovery/data-protection findings.** The existence of all 36 modules is not proof of end-to-end operation.

## Findings

### A-01 · P0 / confirmed and reproduced — Bash nounset crash in mandatory plugin module

- **Evidence:** `lib/group-d.sh:20-23`, particularly `local id=$1 commit=$2 dest=$3 version=$4 stamp="$MI_STATE_DIR/d20-$id" rc expected digest`; `lib/module.sh:9-11` enforces `set -u`; `modules/manifest.conf` makes `d20` mandatory.
- **Failure:** Bash expands the right-hand side of `stamp` before `id` is initialized by that compound `local` declaration. With `set -u`, calling `mi_d_source_verify` exits with `id: unbound variable` and code 127.
- **Reproduction:** `bash -u -c 'source lib/module.sh; source lib/group-d.sh; MI_STATE_DIR=/root/foo; mi_d_source_verify filesystem-queue aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa /root/foo/bar 1.1.0'` from the extracted archive (rooted working directory). Observed `lib/group-d.sh: line 21: id: unbound variable`.
- **Fix:** Remove unused `stamp` (and other unused locals), or assign it on the next line. Add a D-stage behavior test with `set -u` and simulated plugin registry/state.

### A-02 · P1 / confirmed and reproduced — interrupted plugin publishing cannot resume

- **Evidence:** `lib/group-d.sh:21-29,47-70`: stage is under `/var/tmp`; artifact is moved into the application under `/var/www` at line 66; both state records are created only at lines 69–70. If a directory exists with no marker, verification returns 20 (line 23).
- **Failure:** A crash after publication and before recording state permanently blocks automatic `--resume`, even if the plugin is valid. An inter-filesystem `mv` may copy rather than atomically rename, increasing the partial-publication window.
- **Reproduction:** With an existing target directory and no `d20-<id>` state record, `mi_d_source_verify` returned 20 in an isolated `/root` fixture (after predefining `id` solely to bypass A-01 for the probe).
- **Fix:** Stage beside the final target, persist intent and content identity, atomically rename on the same filesystem, and safely reconcile the post-rename/pre-marker state by independently verifying the pinned content before adoption.

### A-03 · P1 / source-confirmed — backups may not be application-consistent

- **Evidence:** `lib/group-e-backup.sh:21-25` dumps MariaDB, then creates a whole-application tarball, while `lib/group-e.sh:37-65,168-181` has continuously restarted email/hit workers. There is no shared application/worker quiescence or transactional snapshot across the DB and file queues.
- **Impact:** A backup can capture the database and filesystem-based Messenger queue at different logical points, risking duplicate or missing sends on recovery. `lib/group-f.sh:37-55` checks file hashes and tar readability, not restore consistency.
- **Fix:** Define a documented consistency boundary, controlled worker pause/drain/snapshot, successful restart, and repeatable recovery test. Clarify that provider acceptance and local acknowledgements cannot always be made atomic.

### A-04 · P1 / source-confirmed — backup scope and retention are incomplete

- **Evidence:** `lib/group-e-backup.sh:7-10,15-34` stores SQL and an application tarball, but does not capture `/etc/mautic-installer/instances/<id>/secrets`, systemd unit definitions, or installer state. There is no retention/size policy or offsite destination in the implemented backup command.
- **Impact:** Complete host recovery is not covered; unlimited daily backups can eventually exhaust disk space.
- **Fix:** Separate application-data restore from full-host disaster recovery; define encrypted secret/system-config escrow, offsite copies, configurable safe retention and disk budget, and a restoration exercise.

### A-05 · P1 / source-confirmed — timer health can be a false positive

- **Evidence:** `lib/group-e.sh:183-194` verifies only whether timer units are enabled/active, not whether the associated oneshot services succeeded; `lib/group-e-health.sh:7-13` checks nginx/MariaDB and only `email`/`hit` worker activity.
- **Impact:** `mautic:segments:update`, `mautic:campaigns:update` and `mautic:campaigns:trigger` can repeatedly fail while the health check still reports success.
- **Fix:** Track last successful completion and age of each scheduled job, recent `Result`/`ExecMainStatus`, and failure thresholds. Expose a distinct health state for campaign processing.

### A-06 · P2 / source-confirmed — no exercised D tests in CI

- **Evidence:** `.github/workflows/bash-tests.yml` runs tests for foundation, A, B, C, E and F; there is no `tests/test-group-d.sh` in the archive. `tests/test-group-e.sh` and `tests/test-group-f.sh` are explicitly static checks.
- **Impact:** The mandatory D-stage runtime bug A-01 was not detected by syntax-only checks.
- **Fix:** Add isolated D tests for first install, re-run, missing plugin, corrupted state, interrupted publish, config rendering, enabled SES/SNS, secret omission, and CLI failure. Include them in CI.

### A-07 · P2 / source-confirmed — plugin catalog is hard-coded, not truly extensible

- **Evidence:** `lib/group-d-plugin.py:13-35` hard-codes exactly two plugin identities and requires exactly two entries with `enabled=true` and pinned commits.
- **Impact:** Adding an approved plugin or disabling a plugin in the JSON file cannot be done declaratively; the Python code must be edited too. This is compatible with the **current** default of two enabled plugins, but conflicts with the longer-term configurable catalog goal.
- **Fix:** Separate a secure approved-plugin allowlist from the selected instance registry; validate schema/dependencies/version pins; keep filesystem queue default-enabled for this deployment policy.

### A-08 · P2 / source-confirmed — unattended upgrade policy omits Sury PHP packages

- **Evidence:** `lib/group-b.sh:285-300` selects Sury for PHP; `lib/group-e.sh:266-275` configures automatic unattended upgrades only for Debian's security origin.
- **Impact:** PHP from Sury does not receive automated security updates from this policy, although it is on the application execution path.
- **Fix:** Define an explicit monitored and staged Sury PHP patch policy; do not silently include all third-party APT upgrades without regression gates.

### A-09 · P2 / source-confirmed — AI-oriented documentation is stale

- **Evidence:** `README.md:4` still says v0.5.0 and 21/36 with D–F pending; `modules/README.md:5` says 13/36 with C–F pending; `docs/ROADMAP.md:14-19,31-38` contains stale future tasks even though all 36 scripts are present. `AGENTS.md` instructs future agents to read the roadmap first.
- **Impact:** Future AI sessions or operators may take incorrect next steps or waste tokens resolving contradictory status.
- **Fix:** Refresh exactly one authoritative status table and link to it from short docs; preserve historical milestones in CHANGELOG rather than duplicated status paragraphs.

### A-10 · P2 / accepted operational limitation — final email ambiguity needs an explicit recovery procedure

- **Evidence:** `lib/group-f.sh:136-149,173-183,217-225` writes email intent before the SES request, refuses automatic re-send if no receipt was written, and withholds public activation. `docs/FINALIZATION.md` acknowledges the ambiguous outcome.
- **Impact:** A process crash in this window can leave an otherwise functioning Mautic installation unpublished until a manual reconciliation. This fail-closed behavior is intentional and security-conscious, but an operator procedure is still necessary.
- **Fix:** Document safe manual reconcile/rotate/resend-and-ack steps (with a deliberate authorization gate), keeping secrets out of logs and shell arguments.

### A-11 · P2 / known design boundary — SES quota not shared across instances

- **Evidence:** `docs/PLUGINS.md:36-39` explicitly limits shared throttling to workers within one Mautic instance; `lib/group-d-payload.py:15-21` applies the configured per-instance SES rate.
- **Impact:** Multiple instances using the same account could collectively exceed the account's 14/s limit.
- **Fix:** Prevent shared-account multi-instance activation without a global quota manager or explicit per-instance rate allocation.

## Executed checks (only code from this ZIP)

| Check | Result | Scope |
|---|---|---|
| ZIP inventory | PASS | 90 entries; path traversal and ZIP symlinks checked prior to extraction |
| `bash -n` | PASS | Installer, Bash libraries, 36 modules, Bash tests |
| `php -l` | PASS | All three PHP helper files |
| Python AST parse | PASS | Python helpers/tests |
| `tests/smoke.sh` | PASS | 53 checks |
| `tests/test-orchestrator.sh` | PASS | 31 checks |
| `tests/test-group-a.sh` | PASS | 76 checks, simulated host |
| `tests/test-group-b.sh` | PASS | 72 checks, mocked packages/SSH/firewall/services |
| `tests/test-group-c.sh` | PASS | 78 Bash, 22 archive/permission unit checks, 2 PHP fixture checks |
| `tests/test-group-e.sh` | PASS | Static unit/timer contract checks (12 generated contracts) |
| `tests/test-group-f.sh` | PASS | Static finalization contract checks |
| `python3 lib/group-d-plugin.py registry config/plugins.json` | PASS | Pinned registry schema only, **not plugin install** |
| `systemd-analyze calendar` | PASS | All five timer expressions parse |
| D-stage nounset probe | FAIL as expected | A-01 reproduced, exit 127 |
| D-stage missing-marker probe | FAIL as expected | A-02 reproduced, status 20 |

**Not executed:** Real installer against Debian 13/Hetzner, live GitHub plugin fetch, SES sends, SNS callbacks, PHP-FPM/MariaDB/Nginx provisioning, real backup restore, end-to-end race/crash testing, ShellCheck/Bats (not installed), or GitHub Actions. Earlier 12-second per-test timeouts were rerun with adequate limits and passed for orchestrator/A/B; they are not counted as failures.

## Prioritized repair order

1. Fix A-01 and add a real group-D regression test (A-06).
2. Make plugin publication resumable and same-filesystem atomic (A-02).
3. Design and test recoverable, consistent backups (A-03/A-04).
4. Improve scheduled-job monitoring and failure detection (A-05).
5. Clarify PHP patching and finalization recovery (A-08/A-10).
6. Refresh AI-facing documentation and evolve the plugin registry safely (A-07/A-09).
7. Validate on a disposable Debian 13 VM, then a controlled Hetzner VPS, before a production release.

## Audit boundaries

Stage 1 focused on source-level orchestration and cross-group state, security, backups, worker scheduling and finalization. A second stage should focus on runtime-specific service behavior, plugin dependency resolution, queue retry semantics and real recovery tests; that requires an agreed disposable target and/or additional tooling. The current report does **not** claim all defects have been found.
