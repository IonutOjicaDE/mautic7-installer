# Group E: systemd operation and backups

## Workload policy
- `e10` runs one native Symfony Messenger worker for each `email` and `hit` queue. No filesystem-plugin supervisor and no automatic `failed` queue replay. Both workers are stopped/restarted by systemd and use the isolated PHP and runtime account.
- `e20` installs three staggered timers (segments update, campaigns update, campaigns trigger), each as a separate `oneshot` service. systemd prevents simultaneous execution of the **same** service; these three jobs may still overlap and require capacity planning. No legacy `mautic:emails:send` cron is installed.
- `e30` runs daily local full-file and SQL dumps, stored with mode 0700 under `/var/backups/mautic/INSTANCE`. A backup includes `config/local.php`, which contains secrets. It is not automatically copied off-server. Retention and restore verification are left to the operator; no automatic deletion/retention policy.
- `e40` installs logrotate policies without changing existing logs. `e50` installs a local health timer (systemd/paths only; F performs functional HTTP/DB health checks). `e60` configures Debian security-only unattended updates, disables automatic reboot and never upgrades Mautic automatically.
- Existing files not created by this installer cause a hard stop, rather than a silent takeover. Module `verify` checks installed unit text and active/enabled status. No actual services have been started during build of these artifacts.

## Caveats
- `systemctl` state checks ensure workers are active, not that SES sends are succeeding or that no messages are duplicated. The plugin and SES are version-pinned in group D.
- Backups are intended for a fresh single-host deployment. For serious production use, establish external encrypted backups, retention, a restore drill and monitoring before relying on them.
- All systemd services must be reviewed on the target Debian 13 host. In particular, PHP writable paths and version-specific Mautic console commands should be tested during deployment validation.
- Native Messenger consumer is chosen to avoid the filesystem plugin's separate supervisor. This compatibility assumption has not yet been integration-tested with the installed plugin.
