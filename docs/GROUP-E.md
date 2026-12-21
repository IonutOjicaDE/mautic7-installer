# Group E: systemd operation and backups

## Workload policy
- `e10` runs one native Symfony Messenger worker for each `email` and `hit` queue. No filesystem-plugin supervisor and no automatic `failed` queue replay. Both workers are stopped/restarted by systemd and use the isolated PHP and runtime account.
- `e20` installs three staggered timers (segments update, campaigns update, campaigns trigger), each as a separate `oneshot` service. A shared lock serializes scheduled jobs within each instance. Different instances can run concurrently. Lock acquisition waits up to 30 minutes and backup/restore gates are checked after acquisition. No legacy `mautic:emails:send` cron is installed.
- Each job records its last result, duration and successful completion under `/var/lib/mautic-runtime/INSTANCE/scheduled-jobs`. The health check reports warnings for runs of at least five minutes and fails for failed jobs, abandoned runs, or a last success older than 30 minutes. Execution is limited to 30 minutes, with a ten-second termination grace period. Messenger workers remain independent.
- `e30` runs daily local application and compressed SQL backups under `/var/backups/mautic/INSTANCE`. A backup includes private configuration. Calendar retention is configurable. See [backup consistency](BACKUP-CONSISTENCY.md) and [restore](RESTORE.md). Off-server copies remain an operator responsibility.
- `e40` installs logrotate policies without changing existing logs. `e50` installs a local health timer, including scheduled-job results. `e60` configures Debian security-only unattended updates, disables automatic reboot and installs the host PHP update monitor. See [PHP updates](PHP-UPDATES.md).
- Existing files not created by this installer cause a hard stop, rather than a silent takeover. Module `verify` checks installed unit text and active/enabled status. No actual services have been started during build of these artifacts.

## Caveats
- `systemctl` state checks ensure workers are active, not that SES sends are succeeding or that no messages are duplicated. The plugin and SES are version-pinned in group D.
- Establish external encrypted backups, a restore drill and monitoring before relying on local backups for production recovery.
- All systemd services must be reviewed on the target Debian 13 host. In particular, PHP writable paths and version-specific Mautic console commands should be tested during deployment validation.
- Native Messenger consumer is chosen to avoid the filesystem plugin's separate supervisor. This compatibility assumption has not yet been integration-tested with the installed plugin.
