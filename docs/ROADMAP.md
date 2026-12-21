# Implementation status and roadmap

This is the authoritative implementation status. The manifest in
`modules/manifest.conf` defines execution order. Historical releases are in
[CHANGELOG.md](../CHANGELOG.md).

## Current state

All 36 module scripts in groups A-F exist. The installer targets Debian 13
and a verified full Mautic 7 release artifact. Implementation and isolated
tests are available. Production readiness has not been established.

| Area | State | Remaining validation |
|---|---|---|
| A-B | Implemented | Clean host, SSH recovery, firewall, Sury keyring and PHP/IMAP |
| C | Implemented | Real artifact, Composer, database grants, FPM, TLS and login |
| D | Implemented | Real pinned sources, Mautic plugin compatibility and SES/SNS |
| E | Implemented | Real systemd timers, workers, backup/restore and PHP update policy |
| F | Implemented | Full finalization, encrypted delivery and public activation |

## Audit progress

| Finding | State |
|---|---|
| A-01 | Fixed; isolated nounset regression test |
| A-02 | Implemented recoverable pinned plugin publication; live validation pending |
| A-03 | Implemented web/job gating and queue drain for backup; live validation pending |
| A-04 | Implemented local backup retention and interactive restore; offsite copies and restore drill pending |
| A-05 | Implemented per-instance job serialization and health records; live validation pending |
| A-06 | Added Group D regression tests and CI entries; Linux CI and live integration pending |
| A-07 | Implemented extensible pinned JSON registry and interactive review; live compatibility pending |
| A-08 | Implemented daily PHP monitoring, SSH approval and optional per-host email; live validation pending |
| A-09 | Documentation status consolidated here |
| A-10 | Implemented authenticated TLS SMTP for final credential email and documented manual reconciliation; live validation pending |
| A-11 | Accepted limitation: SES throttling is per instance; multiple instances require an additional method to limit aggregate sending |

See [PHP updates](PHP-UPDATES.md), [plugins](PLUGINS.md),
[backup consistency](BACKUP-CONSISTENCY.md), [restore](RESTORE.md),
[group E](GROUP-E.md) and [finalization](FINALIZATION.md) for operating details.
The local audit progress file under `.ignore/` contains session verification
notes. The original audit report describes the v0.8.1 archive.

## Verification and release gates

Local checks during the audit work included Bash syntax, isolated Bash scenarios
and Python tests. Some Windows runs used temporary adapters for Linux tools.
PHP CLI, Bats and ShellCheck were unavailable for several local runs. The CI
workflow defines Linux checks; a successful current GitHub Actions run has not
been confirmed. No live end-to-end provisioning or production release is approved.

1. Run ShellCheck, Bats and Python/PHP tests in Linux CI.
2. Test a clean disposable Debian 13 VM, rerun/resume, failure injection, reboot,
   SSH recovery, TLS renewal, backup and restore.
3. Validate pinned Mautic/Composer artifacts, Sury PHP/IMAP, real plugin
   compatibility, SES/SNS and notification behavior on the target.
4. Perform controlled Hetzner acceptance before any production release.

## Open decisions

- Decide whether Adminer is required for the first release and how to restrict access.
- Confirm offsite backup storage and retention policy before relying on disaster recovery.
- Decide whether transactional opt-in SSH hardening should be implemented later.

## Backlog - authenticated web approval

- Future integration with [mautic-commands](https://github.com/IonutOjicaDE/mautic-commands)
  after its Mautic 7 adaptation. The email should link to the authenticated
  `commands.php` page without an action or approval token in the URL.
  The operator can review and approve the update after signing in.
- Keep web integration disabled until reviewed. Use HTTPS, CSRF protection,
  authentication and a narrowly scoped privileged helper that revalidates the
  approved package versions. Do not deploy the legacy arbitrary-command
  interface. Retain SSH approval as a fallback.
