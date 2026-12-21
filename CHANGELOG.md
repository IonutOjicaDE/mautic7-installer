# Changelog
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
