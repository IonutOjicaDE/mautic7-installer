# Audit processing progress

Source report: `AUDIT-0.8.1-stage1.md`.
Keep the source report unchanged. Update this file after each finding.

## Status as of 2026-12-20

| Finding | State | Implementation and remaining verification |
|---|---|---|
| A-01 | Fixed, isolated test | Removed the nounset failure in `lib/group-d.sh`; `tests/group-d-source-verify.bats`. |
| A-02 | Fixed, isolated tests | Incomplete publications are replaced from validated pinned Git staging during the running installation. Recorded drift remains blocked. See `lib/group-d.sh` and `tests/group-d-recovery.bats`. |
| A-03 | Implemented, live validation pending | Web gate, scheduled-job wait, queue drain and worker stop in group C/E. See `docs/BACKUP-CONSISTENCY.md` and `tests/group-e-quiesce.bats`. |
| A-04 | Local implementation, live validation pending | Local retention, interactive managed replacement and private single-instance recovery on a fresh host. See [restore procedure](../RESTORE.md) and [current status](../ROADMAP.md). |
| A-05 | Implemented, live validation pending | Per-instance shared lock, bounded wait and execution, persistent results and success age, systemd health checks. See `lib/group-e-job*.sh` and `tests/group-e-jobs.bats`. |
| A-06 | Implemented, CI run pending | CI now runs D-stage source, publication, configuration and CLI recovery tests plus PHP bridge and payload tests. Local Bash scenarios and payload tests passed; PHP and Bats unavailable locally. |
| A-07 | Implemented, live validation pending | Extensible JSON registry, dependency validation, pinned source checks and interactive correction. See `docs/PLUGINS.md`. |
| A-08 | Implemented, live validation pending | Daily PHP monitoring, exact-version SSH approval and optional host-level SES email. See `docs/PHP-UPDATES.md`. Authenticated web integration remains in the backlog. |
| A-09 | Completed | Consolidated authoritative status in `docs/ROADMAP.md`; refreshed README, module and agent guidance links. |
| A-10 | Implemented, live validation pending | Final credential email uses user-provided TLS SMTP credentials, with S/MIME and fail-closed markers. Manual reconciliation is documented in `docs/FINALIZATION.md`. |
| A-11 | Accepted limitation | Per-instance SES throttling remains unchanged. Multiple instances require an additional method to limit aggregate sending; see `docs/PLUGINS.md`. |

## Decisions and boundaries

- A-02 uses the existing Git-based plugin installation.
- A-03 drains all queues before backup; scheduled work is gated while workers
  finish. On failure, abort backup and restore access and scheduling.
- A-04 retention defaults to 3 daily, 2 weekly, 2 monthly and 1 half-yearly.
  External cloud storage is deferred.
- Restore supports a provisioned separate target or replacement of a managed
  instance, with an explicit optional safety backup and separate activation.
  Target database credentials and URL are rebound; application secret is kept.
- A-05 serializes scheduled jobs per instance. Different instances may run
  concurrently; email and hit workers remain independent. Warn at five minutes,
  limit execution to 30 minutes and fail health after 30 minutes without success.
- A-06 adds isolated Group D regression tests. Plugin initialization records
  completion only after successful CLI commands. Configuration is restored
  when cache clearing fails so the next apply can retry.
- A-07 allows new pinned plugins in the JSON registry. Interactive corrections
  require confirmation. Existing plugins are never automatically removed.
- A-08 uses manual approval of exact PHP package versions. Optional email
  is deduplicated per VPS and version set. Defer authenticated web approval
  until the Mautic 7 adaptation of `mautic-commands` is reviewed.
- A-09 consolidates implementation and audit status in `docs/ROADMAP.md`.
  Historical release information remains in `CHANGELOG.md`.
- Changes are in the working tree. Review `git status --short` before committing.
  The original audit describes the v0.8.1 ZIP; current code has changed.

## Verification and resume

The latest local checks included Bash syntax, ShellCheck at warning severity,
11 isolated Bats tests and Python restore/backup tests. One backup-catalog test
was skipped on Windows. Live Debian 13, MariaDB, Nginx/FPM, systemd and full
backup/restore acceptance remain unverified. No production release approval.

A-05 local checks passed with Git Bash, using a temporary Perl flock adapter
because util-linux flock is unavailable on Windows. Bash syntax, group E
contracts, scheduled-job scenarios and backup quiescing scenarios passed.
Native Linux flock, ShellCheck, Bats and live systemd/Mautic validation remain
pending locally. CI includes ShellCheck and the new Bats test.

A-06 Bash scenarios and payload tests passed locally. The PHP bridge tests
were skipped because PHP CLI is unavailable on Windows. Bats and ShellCheck
were not run locally. CI execution and live Mautic integration remain pending.

A-07 local checks passed for registry validation, dependency ordering,
interactive confirmation and Group D Bash regression scenarios. Remote source
fetches, live Mautic compatibility and Linux CI remain unverified locally.

A-08 Bash syntax and isolated APT policy checks passed locally. Linux APT,
systemd, PHP-FPM, Mautic and SES integration remain untested locally.

A-09 updated the status documents and links. No provisioning code changed.

A-10 uses authenticated TLS SMTP for final credential email independently of SES. Isolated SMTP and Group F checks passed. Live delivery and recovery remain unverified.

A-11 is accepted as an operational limitation. No cross-instance limiter was implemented.

This file is under `.ignore/` and is local to this workspace. Copy it securely
with the source report if continuing on another machine.
