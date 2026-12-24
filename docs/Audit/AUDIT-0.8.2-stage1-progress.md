# C2 audit remediation progress

The [audit](AUDIT-0.8.2-stage1.md) records the findings. The [roadmap](../ROADMAP.md) remains authoritative for implementation and verification status. This file records the decisions and evidence needed to resume work. These changes are in the local working tree and have not been pushed.

## Lot 1 — Restore imports and CI dependencies

| Finding | Progress |
|---|---|
| A-01 | The restore target explicitly sources the quiesce library. A Bats regression checks both functions through the restore entry point. The direct Bash import check passed locally. |
| A-05 | The workflow installs Bats, ShellCheck and PHP CLI before tests and retains the existing checks. This finding remains open until the complete updated Linux CI workflow passes. |

## Lot 2 — Isolation and maintenance

| Finding | Progress |
|---|---|
| C-01 | c50 checks for duplicate managed hostnames before publishing or reloading a vhost. The local fixture rejected a duplicate. Linux CI includes a two-vhost test that checks the existing route remains available. |
| C-02 | Fresh installations and fresh-host restores use a private Nginx Unix socket for application probes as root. The owner scoped C-02 to these flows. Normal c50 and c60 actions stay blocked on active instances. Linux CI and live Debian 13 validation remain pending. |
| C-03 | The public `ready` marker and the advisory request lock are separate. The request lock is root-owned and readable by the target runtime group. FPM takes a shared lock, and backup and restore take the exclusive lock. The CI fixture checks access from both runtime identities and verifies request draining. |
| C-04 | Accepted risk. For the one-time credential email on a fresh host before public activation, the owner accepts that the SMTP password is present in the sender process under the Mautic Unix identity. The existing S/MIME attachment encryption, mandatory TLS and block on automatic resend after an ambiguous outcome still apply. Revisit if sending becomes periodic or runs after public activation. |
| A-03 | A job that acquires its instance lock during maintenance defers successfully without altering its health records. A genuine lock timeout still returns 75. Both paths passed locally with a mocked flock. |
| A-04 | Administrative operations acquire the installation lock before the exclusive host coordination lock. Scheduled backups and backup recovery use the shared host lock. Scheduled backups take the instance catalog lock before the request lock. Fresh-host restore holds the exclusive host lock during import. The initial backup in f20 uses the helper with the inherited exclusive host lock. The f20 call contract passed with a mocked backup. See the [pending live checks](#a-04-debian-13-validation). |

### A-04 Debian 13 validation

Run these checks on Debian 13 with real systemd services. All four are pending.

- [ ] Start a scheduled backup and attempt an installer operation that takes
  the exclusive host lock. Verify that the operation exits on the busy lock
  and that the backup completes.
- [ ] Hold the exclusive host lock through the installer and
  trigger the scheduled backup service. Verify that the backup exits before
  setting its maintenance marker or stopping workers.
- [ ] Run f20 from the installer. Verify that the initial backup uses the
  inherited exclusive host lock, completes and publishes a valid backup set.
- [ ] Interrupt a scheduled backup after it sets its maintenance marker.
  Run backup recovery through systemd and verify that it clears the
  marker, restores web access, and resumes workers and scheduled jobs.

## Lot 3 — Recovery and activation

| Finding | Progress |
|---|---|
| B-01 | `install.sh --module c80` can recreate a missing verification marker on an active instance under the host lock. It checks activation, web and TLS configuration, sealed permissions and the private login probe. It preserves a valid marker and rejects malformed markers or failed checks. The orchestrator regression exercises the command and checks that it leaves the activation markers intact and never calls c80 apply. Linux CI and live Debian 13 validation remain pending. |
| B-02 | c70 can recreate its completion record after matching the saved intent and verifying the existing configuration, initial administrator and migration state. The reconciliation path does not rerun Mautic initialization. Ambiguous or partial state still requires manual review. |
| F-01 | The approved activation order records `f40.verified` before atomically publishing `live`. Resume revalidates prepared state when publication is pending. Local interruption tests covered failure before publication and a process kill immediately after rename, preserving the active gate and SMTP receipt where applicable. |
| F-03 | [Finalization recovery](../FINALIZATION.md) documents `--module f30` followed by `--resume`. A local fixture checked targeted cleanup and rejection of an unexpected file mode with simulated Unix ownership. The orchestrator suite covers recovery with real filesystem permissions on Linux. |

## Lot 4 — Plugins, cache and SES/SNS

| Finding | Progress |
|---|---|
| B-03 | Registry review runs only when the enabled dependency tree requires d20. With an invalid registry, the real dispatcher and mocked host prerequisites allowed b10 and rejected d20, a dependent module, and a full install. A valid registry allowed the dependent repair. |
| B-04 | The installer appends [module timing records](../ARCHITECTURE.md#module-timing-journal) with a new run ID on each invocation, including resume. The orchestrator regression checks the failed call, its dependency's requesting stage, and the appended continuation. Debian 13 timing and any verification-policy changes remain pending. |
| D-01 | d20 checks declared dependencies against the installed release and selected PHP before publishing each plugin and when verifying existing plugins. The check verifies that the SES client and SNS validator load through the release autoloader. Fresh-host restore reuses the check before activation. Incompatibility requires a compatible artifact prepared off the target host. Linux CI and live release compatibility remain pending. |
| D-02 | d10, d30 and d40 record a private pending marker before replacing `local.php`. On resume they refresh the production cache even if the file already matches, then boot the Mautic console and verify the stage settings through Mautic's configuration helper. Tests cover interruption immediately after publication and rejection of an effective settings mismatch. Linux CI and live Debian 13 validation remain pending. |
| D-03 | Accepted risk. The owner retained SES pin `e9d96d68a48846257fd674afeafdb8bc9aac649f`. Initial attempts share the configured budget; inline retries can temporarily exceed it. Reassess retry accounting with concurrent mock SES tests if a replacement revision is proposed. Live SES/SNS acceptance remains pending. |
| D-04 | Accepted risk. The Composer audit in c40 remains mandatory. Public activation uses that result without repeating the audit, including after fresh-host recovery. Advisories issued after c40 may go undetected before activation. |
| D-05 | Accepted risk. On fresh installations, the installer writes a supplied SNS topic as entered, without AWS-format checks. With no topic it leaves SNS for manual setup. Recovery preserves the backed-up application settings. SNS subscription and callback delivery remain live acceptance checks. |
| A-02 | `install.sh` is the sole entry point for fresh installation and backup recovery. Recovery preserves the backup SES/SNS settings, reports a detected Mautic path or matching database, and resumes a recorded recovery from the same backup. Live Debian restore, SES sending and SNS callbacks remain pending. |

## Group E package maintenance

| Finding | Progress |
|---|---|
| E-01 | b10 disables periodic APT actions and verifies the merged policy with apt-config. It runs the initial `apt-get update` and `apt-get upgrade` before prerequisite installation. Further upgrades are manual. Debian 13 acceptance is pending. |
| E-02, E-04, E-05 | The former PHP update monitor, notifications and approval workflow were removed. Updates are performed directly by the operator. |
| E-03 | e30 requires SMTP settings and secrets. The backup service records success and reports failure, and the health service reports missed daily UTC slots. A private intent deduplicates SMTP submissions and permits retry after a confirmed pre-submission failure. The initial backup failure is also reported. Isolated tests cover failed, missed, running and successful backups and SMTP failure. Live systemd and SMTP delivery remain pending. |

## Verification and continuation

- Local checks passed for `git diff --check`, Bash syntax and isolated restore import, job deferral, archive/queue, finalization and marker-recovery scenarios. The local fixtures simulated host services and some Unix permissions. The Python registry, SNS payload, mocked SMTP and available backup/restore checks passed, with platform-dependent skips reported during the runs.
- The Group C archive suite could not initialize its `/root` fixture on Windows. The full Linux integration suites, Bats, ShellCheck and PHP-dependent checks were not run locally. The two-vhost/identity test and the full Linux CI workflow have not run for these changes.
- Keep A-05 open until a complete Linux CI run passes. Live gates still include two-instance Debian 13 isolation and maintenance, recovery and restore, and SES/SNS acceptance.
- Resume lot 4 by validating D-01, D-02 and A-02 on Debian 13 and completing live SES/SNS acceptance.
