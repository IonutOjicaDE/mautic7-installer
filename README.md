# Mautic 7 Installer

Interactive Bash installer for a fresh Debian 13 host. It installs Nginx,
MariaDB, PHP 8.5 from DEB.SURY.ORG, the separate `php8.5-imap` extension and
a full Mautic 7 release ZIP. It initializes Mautic and creates the
administrator account using the Mautic CLI.

## Run

From a local checkout, run as root:

```bash
bash scripts/mautic-install.sh
```

Once this revision is published on the repository's `main` branch, the same
entry point can download its modules:

```bash
bash <(wget -qO- https://raw.githubusercontent.com/IonutOjicaDE/mautic7-installer/main/scripts/mautic-install.sh)
```

Point the public hostname at the server before installation and allow inbound
TCP ports 80 and 443. Enter a stable Mautic 7 release version from the
[official releases](https://github.com/mautic/mautic/releases), the hostname
and the administrator email. Supply the authenticated SMTP relay settings
for the final email.

## Plugins

Fresh installations deploy the GitHub bundles listed in
[`modules/c05-copy-plugins.sh`](modules/c05-copy-plugins.sh), even when the
local plugin source prompt is left blank. Add one `owner/repository` entry
to the `github_plugins` list for each bundle. The installer selects the
highest stable `X.Y.Z` or `vX.Y.Z` tag. If there are no stable tags, it
uses the commit at the head of the default branch and reports that choice.
The repository must have exactly one `*Bundle.php` file at its root. The
installer checks that the file declares the matching class and uses that
class name as the directory name.

Prepared local bundles are copied first. If a destination already exists,
the installer skips the incoming bundle and records that result in the
terminal summary and final email. Recovery keeps the bundles from the
archive. Use **Install/Upgrade Plugins** in Mautic to register deployed bundles.

The main script lists the modules in execution order. To print that list without
installing anything, run `bash scripts/mautic-install.sh --list`.

## Sign in

Open the HTTPS address shown in the installation summary and sign in using
`/root/mautic-admin.txt`. Adminer uses `/adminer.php` on the same
HTTPS hostname. Use `/root/mautic-adminer.txt` for HTTP authentication and
`/root/mautic-database.txt` for the database login.

Nginx redirects HTTP to HTTPS while keeping the ACME challenge path available.
The installer uses Debian's `lego` package to obtain the Let's Encrypt
certificate. The `mautic-acme-renew.timer` checks the certificate daily and
reloads Nginx after a successful renewal.

## Final report and credentials

The final step sends the installation summary to the Mautic administrator
email using `sendemail` over authenticated SMTP with verified STARTTLS
(default port 587). The generated database, Adminer and Commands credentials
are attached. A fresh installation also attaches the generated Mautic
administrator credentials. A recovery keeps the existing Mautic account
password and attaches only credentials generated during recovery.

The SMTP password is read without echo and is used only for this message.
The attachments are regular email attachments. The SMTP relay settings for
this message are separate from the Mautic mail transport and the scheduled
job alert relay. If SMTP acceptance cannot be confirmed, the installer reports
the failure and the credential files remain under `/root/`.

## Mautic Commands

Open `/commands.php` on the same HTTPS hostname and authenticate using
`/root/mautic-commands.txt`. The page runs a fixed catalog of Mautic 7 console
operations as the PHP-FPM user. It takes the scheduled jobs' lock without
waiting and limits each web operation to 55 seconds before requesting
termination. Messenger workers continue independently.

Cleanup is available as a preview. Backup, operating-system maintenance,
automatic updates and site-specific SQL from the old utility are outside the
web catalog. The installer downloads `commands.php` and `commands.sh` from
the `main` branch of [mautic7-commands](https://github.com/IonutOjicaDE/mautic7-commands).

## Scheduled jobs

Systemd runs the main Mautic cycle every minute. It retains the order and batch
sizes from the original scheduler. Monitored inbox fetching is eligible once
per 10-minute slot when PHP IMAP is available. Reports are eligible once per
hour. IP lookup data is refreshed daily at 01:01. Cleanup of data older than 180
days runs at 01:30 on the first of each month, in the server's local time.

The `email` and `hit` Messenger workers run as independent, continuous
systemd services. They can run alongside each other and the scheduled jobs.
Systemd restarts workers after they exit, including after their hourly recycle.
The installer sets up separate database queues when the release ships the
Doctrine transport. A service starts its worker only for an asynchronous
transport. Start the corresponding service after enabling a queue later.

Scheduled Mautic jobs share one lock. Systemd skips overlapping activations of
the same cycle. Edit `/etc/mautic-installer/job-limits.conf` to set soft and
hard limits (seconds) for each job. The next invocation reads the new limits.
Jobs start with a 110-second hard limit. At this limit the runner sends TERM
and allows up to five more seconds before KILL. The soft limit only marks the
journal. The cycle continues after a job fails or times out.

The persistent `/var/lib/mautic-jobs/durations.tsv` records UTC time, job,
duration, soft limit, hard limit, exit code, outcome and exceeded threshold.
Hard overruns also enter a daily email digest scheduled for 01:21 server time.
The digest is sent to the Mautic administrator email once SMTP is configured.
Pending events are cleared only after SMTP accepts the digest.

As in the legacy scheduler, the sixth cycle with at least one hard overrun
suspends subsequent main cycles. Multiple overruns in one cycle count once.
The current cycle finishes. Maintenance timers and Messenger workers continue.
The counter survives reboot and resets when a digest is accepted before
suspension. Once suspended, sending a digest does not resume the cycle.
After investigating the journal and fixing the cause, run:

```bash
systemctl start mautic-jobs@resume.service
```

Create `/etc/mautic-installer/alerts.msmtprc` as root with mode `0600` and
configure the default msmtp account, for example:

```text
account default
host smtp.example.com
port 587
tls on
tls_starttls on
auth on
from alerts@example.com
user alerts@example.com
password REPLACE_WITH_YOUR_SMTP_PASSWORD
```

```bash
systemctl list-timers 'mautic-jobs-*'
journalctl -u 'mautic-jobs@*.service'
systemctl status mautic-worker@email.service mautic-worker@hit.service
```

## Back up and recover

The local backup runs daily at 01:10 server time. To run it manually:

```bash
systemctl start mautic-backup.service
journalctl -u mautic-backup.service
```

The service gates HTTPS, stops PHP-FPM, and waits for the scheduled-job lock.
The continuous workers drain the managed MariaDB Messenger queues while the
producers are blocked. The backup includes delayed and in-flight rows in the
queue check. It stops both workers and confirms zero rows before taking the
snapshot. A failed or unmanaged queue, or a drain longer than five minutes,
aborts the backup. The service reopens the site and restarts the workers after
the attempt, including failures.

Each successful run publishes a root-only `mautic-*.tar.gz` in
`/var/backups/mautic/`, containing a MariaDB dump and the application files
with configuration, plugins and media. Cache and runtime logs are excluded.
Successful backups prune local archives older than eight days. This workflow
assumes a single managed instance with local Doctrine or synchronous
transports. Pause external producers and direct CLI commands before backup.

Copy a trusted archive from this installer to a clean Debian 13 server and
run the same installer in recovery mode:

```bash
bash scripts/mautic-install.sh --restore /root/mautic-backup.tar.gz
```

For a live cutover, stop sending and processing jobs on the old host and
point the intended hostname at the new host before requesting HTTPS. The
installer restores the saved version, database, users, configuration, media
and plugins. It preserves the Mautic account passwords and mail settings,
creates new local database and tool credentials, and issues a new TLS
certificate. Host configuration and installer-side SMTP credentials are
provisioned separately. Use only archives made by this installer and keep
copies off the source server.

## Current scope

The active modules are under `modules/`. The original Mautic 5 installer is
archived locally in `.ignore/mautic5-installer/`. See [AGENTS.md](AGENTS.md)
for the agreed scope and layout. This pass covers
the interactive provisioning flow through Mautic CLI initialization and the
systemd Mautic jobs, local backups and fresh-host recovery. Installation journaling
and resume, the duplicate-contact report and log rotation are pending.
The legacy direct SQL rewrites of email HTML and the recurring
permission resets are outside this migration.
