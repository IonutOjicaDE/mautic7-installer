# Architecture
Architecture specification based on owner-approved decisions. Current implementation and validation status are in [ROADMAP.md](ROADMAP.md).

## Target
Fresh Debian 13, Nginx, MariaDB, PHP 8.5 preferred / 8.4 fallback, PHP-FPM, IMAP, HTTPS, Mautic 7. Support official or custom verified release artifacts. The installer provisions one instance per host. No automatic migration of existing servers.

## Execution
`install.sh` uses an explicit ordered manifest of module IDs. Run each module as a separate Bash process with a common library and validated config. Shared library may be sourced; executable modules may not. Acquire a host-wide installation lock with flock. Check the private host installation session first. Resume only a running session for the same instance. Without a session, reject existing Mautic in the managed layout or recognizable common locations. Record the session before applying modules and mark it complete after f40. Refuse further installation after completion. The OS version is not checked; Debian 13 remains the target. Read-only preflight precedes any system changes. Validate all required configuration before applying changes. Each module checks prerequisites, verifies existing desired state, applies only necessary changes, then verifies postconditions. Persist completion atomically only after verification. On resume, revalidate prior stages and stop on unexpected drift; never blindly skip stages. Incomplete plugin replacement follows the owner decision below. Optional failures are explicit warnings; required failures stop. `--check`, `--plan`, `--status`, `--list` do not modify server state. No universal rollback promise: record partial changes, use safe targeted recovery, and require explicit consent for destructive operations.

### Module timing journal

The installer appends `module_timing` start and end records to the private
`/var/log/mautic-installer/INSTANCE/install.log` for each module invocation,
including calls from `--check` and `--status`. These inspection actions only
write diagnostic logs. The journal includes the module, action, requesting
stage, Unix timestamp, run ID and call number. The end record adds the
module's exit code and elapsed milliseconds from Linux uptime, with
10-millisecond resolution. Module output and command arguments are excluded
from timing records.

Each invocation, including `--resume`, gets a new run ID. Pair records using
`run_id` and `call`. A start without an end has no recorded outcome. Exclude
these incomplete pairs when measuring durations. For dependency checks,
`requested_by` identifies the stage that triggered the traversal.

## Owner decision on installation lifecycle

The owner approved this policy on 2026-12-23.

- Check for a running installation first and resume only that instance.
- Without a running installation, refuse to install if Mautic already exists.
- After successful completion, refuse further installation on the host. Read-only inspection remains available.
- Do not check the Debian version or whether the entire host is clean. Debian 13 remains the target and technical prerequisite checks remain enabled.
- During a running installation, replace an incomplete plugin publication after validating the pinned Git staging copy. Fully recorded plugins retain integrity checks.
- On a new host, display the backup inbox and ask before starting installation or recovery. Bind recovery to the chosen set and keep the instance private until separate activation approval. See [the restore procedure](RESTORE.md#recover-on-a-new-server).

## Filesystem
| Path | Purpose |
|---|---|
| /opt/mautic-installer | versioned installer, root-owned |
| /etc/mautic-installer/instances/ID | validated config and private secrets |
| /var/lib/mautic-installer/ID | instance state and artifact manifest |
| /var/lib/mautic-installer/_host | private host-wide installation session and initial APT update marker |
| /var/log/mautic-installer/ID | redacted logs |
| /var/www/mautic/ID | full-release root (group C supports this layout only) |
| /var/lib/mautic-runtime/ID | dedicated runtime home and sessions |
| /var/www/mautic-control/ID | root-controlled local/public activation markers |
| /var/www/mautic-acme/ID | independent ACME webroot |
| /usr/local/lib/mautic-installer | pinned Composer PHARs |
| /var/backups/mautic/ID | protected backups |
| /etc/systemd/system | instance-specific units |
Use a dedicated Unix user and PHP-FPM pool per instance. Code owned by deployment owner; runtime user writes only required data directories. Restrict configuration, backups and secrets; never place them in public root. Preserve unrelated server files and existing cron entries.

## Configuration and secrets
Config is data, not executable shell. Parse allowlisted keys without eval/source; reject invalid or duplicate keys, unsafe paths and unsupported values. Use root-owned config and secrets files (0600, parent 0700); validate ownership, permissions and symlinks before reading. Generate secrets once using CSPRNG; preserve on resume. Runtime receives only required application credentials. Avoid command-line secrets where interfaces permit; redact logs and disable xtrace for secret handling. Keep MariaDB root socket authentication if supported. SSH key-based access, no enabling root password login. Group B uses a manual SSH bootstrap gate, then guarded UFW activation; see MODULES.md.

Owner requires optional password email delivery. Proposed default off, explicit opt-in; verified recipients, authenticated SMTP with certificate-validated TLS, encrypted attachment, passphrase via separate channel, no plaintext fallback. Failure must not erase the local recovery copy or mark notification sent. Do not send root SSH/DB credentials or SMTP credentials. Scope and encryption format await final design; do not silently substitute plaintext.

## Supply chain
Pin installer revision and Mautic artifact version plus SHA-256 from trusted provenance. Download to temporary file, verify before extraction, reject unsafe paths. Build custom Mautic artifact in CI with locked Composer dependencies and assets; do not resolve unreviewed dependencies on production host. Composer runs unprivileged; keep advisory blocking enabled and audit the resolved dependency set. PHP repository trust uses dedicated keyring and signed-by; verify PHP/IMAP availability before installation, no silent fallback. Node/npm only on server if a documented requirement exists.

## Runtime
Nginx routes only intended public resources and front controller; deny config, backups, vendor, hidden files and arbitrary PHP execution. Validate nginx -t before reload. TLS via Certbot with explicit staging/production mode; verify renewal. Database local-only; instance-scoped grants. Group C provisions deterministic hashed account/schema names, checks locked Unix identity and DB grants, and seals config/local.php root-owned (0640) with the instance group. Only var, media/files and media/images are runtime-writable; no public access to uploaded files, and uploaded images are restricted to raster formats. Public activation remains a later finalization step; initial local login requires c80. See group C policy. PHP settings in managed drop-ins, sized for host RAM. Install SES/SNS only when configured and plugin compatibility proven; account-wide sending limit is 14 messages/s, proposed operational cap 12 messages/s across all workers and instances, not per worker. Verify SNS signatures and subscription handling; avoid logging credentials or sensitive payloads.

Prefer systemd timers and supervised Messenger services. Verify actual Mautic 7 command/transport names before enabling; no automatic failed-message consumption without retry policy. Backup database, application persistent data, configuration and release manifest; protect and copy off-host; test restore. Upgrade/rollback separate from initial provisioning. Adminer optional, private access only; commands.php disabled by default. No legacy SQL import or ad hoc source modifications.

## Quality gates
ShellCheck, Bash syntax, Bats unit tests; Debian 13 VM integration with systemd; fresh install, rerun, failure injection, resume, reboot, TLS, permissions, backup/restore and SES/SNS smoke tests as configured. Validate PHP 8.5 and fallback separately. Do not claim reproducibility or production readiness until clean Hetzner installations pass. Log versions and artifact hashes; reproducibility means verified equivalent target state, not necessarily identical package bytes unless an APT snapshot is pinned.
