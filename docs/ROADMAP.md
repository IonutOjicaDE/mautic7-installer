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
| E | Implemented | Systemd timers, workers, backup/restore and manual package maintenance |
| F | Implemented | Full finalization, encrypted delivery and public activation |

The installer records a host-wide running or completed installation session.
It resumes only the same running instance and refuses installation after
completion or when an existing Mautic installation has no running session.
The default invocation lists local backups and offers the continuation allowed
by the recorded session. Stopping is the default choice.
Debian 13 remains the target without an OS version check. Linux integration
validation of this lifecycle is pending.

## Audit progress

The [C2 audit](Audit/AUDIT-0.8.2-stage1.md) covers
Groups A through F. For C2 A-01, the restore target explicitly loads the
quiesce helpers and a Bats regression test checks their availability.
For C2 A-05, the workflow explicitly installs Bats, ShellCheck and PHP CLI.
The attached CI log for `9cd14dc` confirms that missing Bats stopped the workflow
before the regression suite. C2 A-05 remains open pending a complete Linux CI run.

C2 A-02 uses `install.sh` as the sole entry point for fresh installation and
backup recovery. Recovery preserves the backup mail settings and refuses a
detected Mautic path or matching preexisting database outside the recorded
recovery session. Live recovery and SES/SNS validation remain pending.
C2 A-03 and A-04 have code changes for planned job deferral and backup
coordination with host changes. Full Linux CI and live Debian 13 restore,
systemd and maintenance validation remain pending.

For B-01, `install.sh --module c80` has a verification-only marker repair
path for an active instance. Linux CI and live Debian 13 validation remain
pending. Group B also has recovery changes for a missing c70 completion
record (B-02). Registry review is scoped to the enabled d20
dependency tree (B-03). B-04 has per-call timing in the installer journal.
Measuring a full run and resume on Debian 13 remains pending.
Group C has code changes for duplicate managed hostnames (C-01), private
pre-activation probes (C-02) and per-instance request lock permissions (C-03).
C-02 applies to fresh installations and fresh-host restores.
Linux CI and live two-instance Debian 13 acceptance remain pending.
C-04 is an accepted risk for the one-time, pre-activation credential email.
Revisit the decision if sending becomes periodic or runs after public activation.
Group D checks declared plugin dependencies and SES/SNS autoloading through
the installed release before activation (D-01). Live compatibility validation
remains pending. Fresh installations configure SES and SNS only from supplied
inputs. D-05 is an accepted risk: the installer passes SNS values through
without AWS-format validation. Recovery preserves the backed-up mail settings.
D-02 resumes interrupted configuration changes by refreshing the production
cache and checking Mautic runtime settings. Live Debian 13 validation remains
pending. D-04 is an accepted risk. The mandatory Composer audit remains in c40.
Public activation does not repeat it, so new advisories issued after c40
may go undetected before activation.
For D-03, the owner accepted that inline retries can exceed the configured
attempt budget and retained the current SES pin. Live SES/SNS acceptance
remains pending.
E-01 disables and verifies effective periodic APT actions. b10 refreshes the
APT indexes and performs the initial upgrade before installing prerequisites.
The PHP monitor, notification and approval flow
were retired, resolving E-02, E-04 and E-05 by removing that workflow.
E-03 records scheduled backup outcomes and reports failed or missed backups
through mandatory SMTP alerts. Live systemd and SMTP validation remain pending.
Live maintenance and recovery validation on Debian 13 remains pending.
Group F publishes the public gate after recording verified preparation (F-01).
Targeted f30 orphan recovery is documented and covered by an orchestrator
fixture (F-03). F-02 and F-04 remain open. Linux CI and controlled Debian 13
acceptance of the recovery paths remain pending.

| Finding | State |
|---|---|
| A-01 | Fixed; isolated nounset regression test |
| A-02 | Implemented recoverable pinned plugin publication; live validation pending |
| A-03 | Implemented web/job gating and queue drain for backup; live validation pending |
| A-04 | Implemented local retention, private single-instance recovery on a fresh host; offsite copies and live recovery drill pending |
| A-05 | Implemented per-instance job serialization and health records; live validation pending |
| A-06 | Added Group D regression tests and CI entries; Linux CI and live integration pending |
| A-07 | Implemented extensible pinned JSON registry and interactive review; live compatibility pending |
| A-08 | Superseded by manual package maintenance |
| A-09 | Documentation status consolidated here |
| A-10 | Implemented authenticated TLS SMTP for final credential email and documented manual reconciliation; live validation pending |
| A-11 | Accepted limitation: SES throttling is per instance; multiple instances require an additional method to limit aggregate sending |

See [manual package maintenance](PHP-UPDATES.md), [plugins](PLUGINS.md),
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
