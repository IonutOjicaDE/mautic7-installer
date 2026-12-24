# Local backup consistency

## Backup email alerts

Authenticated SMTP with TLS is required before e30 enables backups. Set
`SMTP_HOST`, `SMTP_PORT`, `SMTP_SECURITY`, `SMTP_FROM` and `EMAIL_RECIPIENT`.
Place `SMTP_USERNAME` and `SMTP_PASSWORD` in the root-private instance
secrets directory as single-line mode-0600 files. The credential email
setting `SEND_PASSWORD_EMAIL` controls the separate finalization email.

On an active instance, the backup timer runs daily at 02:15 UTC. A failed
run is reported at service exit. The health timer checks every ten minutes
for due runs without a completion and allows two minutes for timer startup.
An in-progress backup can finish within its service timeout. After downtime,
the health timer reports one outstanding date per check until it has caught
up. A failure during the initial backup also raises an alert.

The installer deduplicates SMTP submissions by scheduled UTC date and
the initial backup. The private `backup-alerts` state records an intent
before SMTP submission and a receipt after SMTP accepts it. A failure
known to occur before submission can be retried. After an ambiguous
outcome, the installer retains the intent and reports the delivery issue
in the journal. Review the SMTP logs before sending a replacement. The
email contains only the instance, backup date and outcome.

The managed backup service uses
`/var/www/mautic-control/INSTANCE/backup-in-progress` as its maintenance signal.
Nginx returns HTTP 503 while it exists. Systemd skips new segment and campaign
jobs through `ConditionPathExists`. Running jobs finish. Jobs still waiting for
the instance lock defer successfully once they see the signal and retain their
previous health records. A lock timeout remains a failure.

Scheduled backups and backup recovery take a shared host coordination lock
before the instance catalog lock. Installer changes and restore
take the host coordination lock exclusively. The installer's initial backup
in f20 runs the backup helper with the inherited exclusive lock. Schedule
manual package maintenance outside backup and recovery windows.

Administrative operations take the installation lock before the host
coordination lock. Scheduled backups take the instance catalog lock before
the instance request lock. Fresh-host restore holds the exclusive host lock
and takes the instance request lock before importing. Scheduled jobs use
their own instance lock and recheck maintenance signals after acquiring it.

The [A-04 verification checklist](Audit/AUDIT-0.8.2-stage1-progress.md#a-04-debian-13-validation)
tracks live Debian 13 coordination checks.

The FPM pool holds a shared lock on the instance's `request.lock` file for each
PHP request. The file is owned by root and readable by the target runtime group
only. Backup and restore take the exclusive lock after creating their maintenance
signals, waiting for requests already in progress. The managed hit and email workers continue until
their queues are empty. Backup then stops both workers and checks all three
queues again, including the failed queue.

Pending, processing, retry and temporary files all prevent a backup. Failed
messages require manual review. The operation aborts after 30 minutes of waiting
for jobs and queues, or after 120 seconds of waiting for web requests. The
service's exit handler restores workers and removes the signal on failure.
An enabled recovery unit handles an interrupted host boot; the backup service
also runs recovery on exit.

This boundary covers the managed Nginx/FPM pool and systemd jobs. External
writers, manual CLI commands and independent consumers must be stopped by the
operator. External email acceptance cannot be made atomic with a local
acknowledgement. Review ambiguous deliveries before retrying.

Fresh installations and fresh-host restores provision the private Nginx probe
and the instance request lock. The installer rejects unexpected changes to
managed configuration on an existing host.

## Local backup sets

Each published directory under `/var/backups/mautic/INSTANCE/` contains
`database.sql.gz`, `application.tar.gz`, `installer.tar.gz`, `backup.meta` and
`SHA256SUMS`. The installer archive includes the instance's private installer
directory (including secrets and the configuration snapshot), installer state,
managed Nginx/FPM/systemd/logrotate files and the instance's Certbot material
when TLS is enabled. It excludes unrelated host configuration.
SQL is streamed directly through gzip. The application archive excludes
`var/cache` and `var/logs`; the live files remain untouched. Log rotation is
managed separately. Other runtime data, including queues and media, remains
in the archive. Version-2 sets with uncompressed `database.sql` remain
supported for verification and retention.

These local sets contain sensitive data and are **unencrypted**. Directories
are root-owned 0700 and files 0600. Protect any copies moved off the host.
Checksums detect corruption; they do not authenticate a backup against an
attacker with root access. Automatic restoration and offsite storage remain
separate work.

## Retention

Edit `/etc/mautic-installer/instances/INSTANCE/backup-retention.conf` as root.
The default policy is

```text
DAILY=3
WEEKLY=2
MONTHLY=2
HALF_YEARLY=1
```

Retention uses UTC calendar days, ISO weeks, months and January–June /
July–December periods. Each tier selects the newest backup from distinct periods
not already represented by a finer tier. The newest set is always kept. Fewer
sets may exist until enough history accumulates. Counts may be 0–999; at least
one must be positive.

Pruning verifies all version-2 and version-3 sets before deleting expired sets. A corrupt
set stops pruning for manual review. Legacy sets without `backup.meta` are
preserved for manual handling. Full checksum verification reads every set
and can consume substantial disk I/O.
