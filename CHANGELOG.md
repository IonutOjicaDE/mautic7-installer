# Changelog
## Unreleased

- E-03: Require SMTP for backup alerts and report each failed or missed scheduled backup once.

- Run the initial APT update and upgrade during provisioning. Disable periodic APT actions and remove the PHP update monitor, notifications and approval workflow.

- Configure SES and SNS when their inputs are supplied. Preserve mail settings entered in Mautic when recovering a backup.

- D-02: Resume interrupted Group D configuration changes by refreshing the production cache and checking Mautic runtime settings before continuing.

- D-01: Check plugin requirements against the installed Mautic release and PHP before activation.

- C2 C-02: Restrict installer login probes to a private Unix socket on fresh installations and fresh-host restores.
- B-04: Append module timings, requesting stages and exit codes to the installation journal with a separate run ID for each invocation.

- B-01: Allow `install.sh --module c80` to recreate a missing permissions verification marker on an active instance after live checks.

- Recover backups through `install.sh` on a clean host, retaining archived SES/SNS settings. Report an existing Mautic path or managed database before recovery. Remove the standalone restore utility.
- Show backups and the recorded session when the installer runs without arguments. Resume the recorded configuration or backup after an explicit selection. Stop is the default.
- Detect local backup sets on a fresh host and require confirmation before starting installation or recovery. Restore a selected instance privately and require separate approval to start workers and publish it.
- Replace incomplete plugin publications from validated staging during a running installation.
- Restrict installation to one host-wide session, allowing recovery before activation and refusing further installation after completion.
- Remove the Debian version check from preflight; Debian 13 remains the target.
- C2 A-01: Load the job and queue quiesce helpers during managed-instance restore.
- C2 A-03: Defer jobs during backup and restore without recording a job failure or success.
- C2 A-04: Coordinate backups and backup recovery with installer, PHP update and restore operations.
- C2 C-01: Reject duplicate managed hostnames before publishing a vhost.
- C2 C-02: Restrict pre-activation application probes to a root-private Nginx socket.
- C2 C-03: Restrict each request lock to root and the instance runtime group.
- C2 B-01 and B-02: Recover missing installation markers after verifying the existing application and activation state.
- C2 F-01: Publish the public gate atomically after recording verified finalization.
- C2 F-03: Document targeted recovery of abandoned installer staging files.
- C2 B-03: Review the plugin registry only when the enabled execution plan requires plugin installation.
- C2 D-05: Reject incomplete SNS topic ARNs before writing the callback allowlist.

## 0.8.1 - Audit
- A-10: Send optional final credential emails through authenticated TLS SMTP with user-provided credentials, independently of SES. Document manual reconciliation.
- A-09: Consolidate implementation and audit status in the roadmap and refresh repository guidance.
- A-08: Monitor managed Sury PHP versions daily and require explicit approval for updates, with optional host-level email notifications.
- A-07: Support additional pinned plugins through a validated JSON registry and interactive review.
- A-06: Retry plugin initialization after CLI failures and restore the previous configuration if cache clearing fails.
- A-05: Serialize scheduled jobs per instance and monitor their results, duration and last success.
- A-01: Fix a Bash nounset crash when verifying mandatory plugins.
- A-02: Recover interrupted plugin publication by comparing against the pinned Git commit.
- A-03: Quiesce managed web requests, scheduled jobs and Messenger queues before local backups; restore service access after failures.
- A-04: Include private installer and managed system configuration in local backups, with configurable calendar retention.
- A-04: Stream SQL through gzip and exclude application cache and logs from backup archives.
- A-04: Add read-only restore preflight with backup selection and target conflict checks.
- A-04: Add interactive managed-instance restore with target database rebinding, optional safety backup and explicit activation.

## 0.8.0 - Group F
- Group F: security, health/initial backup, narrow cleanup, redacted summary/public gate, optional encrypted S/MIME credential email over SES.
- Email uses fail-closed intent/receipt markers; no automatic retry after ambiguous outcome.
- Static checks only; no live installation or SES delivery tests.

## 0.7.0 - Group E
- Added six systemd-based operation/maintenance modules and non-mutating contract tests.
- One email and one hit worker; no failed queue replay or parallel filesystem supervisor.
- Added daily local backup and local health probe helpers.

## 0.6.0 - Group D
- Add modules, pinned plugin registry, filesystem Messenger DSN, SES/SNS configuration and rate policy checks.
- Enable Filesystem Queue from first install; set example SES/SNS profile enabled.

## 0.5.0 - Group C
- Implement c10–c80, pinned Composer, dedicated Unix account and scoped MariaDB database, bounded atomic full-release ZIP extraction and immutable-file manifest.
- Add isolated PHP-FPM/Nginx configuration, Certbot webroot lineage, stdin-only CLI bridge and sealed config. Public web activation remains closed until finalization.
- Add group-C configuration, tests and docs. No live Mautic/Composer/DB/TLS deployment validated.

## 0.4.0 - Group B
- Implement b10–b90 with guarded host preparation; b30 verifies manually hardened key-only SSH, b40 refuses unknown firewall rules.
- Install Nginx, local MariaDB, versioned PHP and IMAP through signed Sury APT; require initial keyring checksum, distinguish PHP 8.5 built-in OPcache. Preserve existing PHP versions.
- Manage only a dedicated FPM INI drop-in; validate, restart and recover newly created config on failure. Extend configuration, tests and CI. No real VPS provisioning.

## 0.3.0 - Group A
- Implement a10–a40 and shared group-A checks; retain the v0.2.0 dispatcher and manifest.
- Read-only OS, resource, route, listener and configuration checks. Generate two instance credentials; reject unsafe paths, malformed secrets and credential loss after verified installation.
- Add isolated tests and CI step. No production provisioning or GitHub CI run.

## 0.2.0 - Foundation
- Include common library v0.1.0, ordered manifest, orchestrator, isolated tests and CI workflow.
- Refuse incomplete provisioning; no actual installation modules implemented.
