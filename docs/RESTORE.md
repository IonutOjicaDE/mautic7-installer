# Restore a managed instance

Run these commands as root on the target Linux server. Backups must be trusted,
root-controlled local directories. Checksums detect corruption and do not
authenticate the origin of a backup.

## Inspect and select

```bash
bash restore.sh --instance source --list
bash restore.sh --instance source --backup 20261220T021500Z-1234
bash restore.sh --instance source --directory /root/backups/source
```

Inspection is read-only. The default source directory is
`/var/backups/mautic/INSTANCE`. Inspection reports conflicts for the source ID.
Use execution with an explicit target ID to restore to a different instance.

## Prepare the target

Provision a managed target using the installer through group E, including its
database, runtime account, matching release and plugins. Keep a new target
private and do not run public activation before restoring. The target needs
its own installer configuration and secrets. Its configured admin username must
exist as an administrator in the backup. The source and target must use the
same pinned release, PHP platform and plugin revisions. An unmanaged instance,
modified managed configuration, mounted application tree or unavailable target
database requires manual preparation.

## Restore and activate

```bash
bash restore.sh --execute --instance source --target destination
bash restore.sh --execute --instance source --target destination --backup 20261220T021500Z-1234
bash restore.sh --activate --target destination
```

Use the source ID as the target ID to replace that managed instance. The tool
asks whether to create a safety backup and requires a typed replacement
confirmation. The standard safety backup drains queues and can send pending
messages. Declining it requires a separate confirmation acknowledging the
absence of a backup. A safety backup can expire the selected source under the
retention policy; if so, select another available backup.

The executor verifies checksums, extracts files into staging, checks the release
and plugins, and tests the SQL import in a temporary scoped database. It upgrades
only exact older managed web and service templates to add the restore gate.
After confirmation it closes web access and scheduled jobs, waits for running
requests and jobs, and stops outbound workers. It replaces the target database
and application, rebinds the database credentials and site URL to the target,
preserves the source application secret, and verifies permissions, schema and
empty queues. Source system configuration and credentials are available in the
backup for reference; target system configuration and credentials are retained.

The instance remains paused after a successful restore. Activation validates it,
asks for confirmation, opens the existing web gate and starts workers. Public
access still depends on the target's existing public gate. Activation may send
newly generated messages.

## Failure and recovery

The restore gate persists across reboot after an interruption. Do not remove
`restore-in-progress` or start workers until the database, application and
permissions have been reviewed. The tool reports the retained staging directory
on failure after the gate closes. The old application may be there as
`previous`. A successful restore removes it. A safety backup is the recovery
source for the previous database. Without one, the previous database is lost
after replacement begins.

For a failed restore, preserve the staging directory and logs, inspect the
database and restore from a verified backup into a separately provisioned target.
Temporary MariaDB resources may remain after a forced kill. Review their names
and ownership before removing them. Activation requires a successful restore
receipt and does not reopen a failed restore.

The backup excludes cache and logs. DNS, external mail services, remote storage,
and integrations require separate verification. SQL objects with source-specific
definers may require manual migration if the scoped trial import fails.
