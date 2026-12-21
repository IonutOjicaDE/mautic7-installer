# Local backup consistency

The managed backup service uses
`/var/www/mautic-control/INSTANCE/backup-in-progress` as its maintenance signal.
Nginx returns HTTP 503 while it exists. Systemd skips new segment and campaign
jobs through `ConditionPathExists`. Existing jobs are allowed to finish.

The FPM pool holds a shared lock on the instance's `ready` file for each PHP
request. Backup takes the exclusive lock after creating the signal, waiting for
requests already in progress. The managed hit and email workers continue until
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

The installer rejects unexpected changes to existing managed configuration.
Existing installations with older generated Nginx, FPM or systemd files need a
reviewed configuration migration before using this flow. Test on a disposable
Debian 13 host before production use.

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
