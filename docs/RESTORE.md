# Restore a Mautic instance

`install.sh` is the only entry point for both a fresh installation and
recovery from a backup.

Run these commands as root on the target Linux server. Backups must be trusted,
root-controlled local directories. Checksums detect corruption and do not
authenticate the origin of a backup.

Recovery requires the backup alert SMTP configuration before enabling backups.
The installer copies the archived SMTP secrets when present. Ensure the
selected backup contains the SMTP settings described in
[backup email alerts](BACKUP-CONSISTENCY.md#backup-email-alerts).

## Recover on a new server

1. Copy the complete backup set to `/root/mautic-restore/SET-NAME` on the new
   server over a protected channel. Keep the original set name. The inbox and
   each set directory must be root-owned with mode 0700. Set files must be
   root-owned with mode 0600. The backups contain unencrypted secrets.
2. Use a trusted installer checkout with the registry revisions saved in the
   backup. The pinned release and plugin sources must be available to prepare
   and verify the host. Install Python 3 on the new server if it is missing.
   Verify key-authenticated SSH and console access. Review the saved SSH port.
   For production TLS, point the domain to the new server in time for Certbot
   to validate it. Application traffic stays blocked until activation.
3. Run `bash install.sh` as root. The installer displays the inbox path. If it
   finds no valid copy, it asks whether to continue with a new installation.
   Choose no to stop and upload or repair a backup. A new installation also
   needs the usual `--instance ID` and private configuration.
4. Choose a set, review the instance, domain, timestamp and versions, and type
   the displayed `RESTORE` confirmation. The installer binds the session to
   the selected set and checks its integrity on resume. It provisions the host
   and an empty database, verifies the matching release and plugins, and
   restores the database and app files without running `mautic:install`.
   It then tests the restored instance through the private login probe.
5. Review the cutover. Stop the old instance if it is still running and check
   the domain and external integrations. Type the displayed `ACTIVATE`
   confirmation to start the workers and proceed to public activation. Press
   Enter to leave the restored instance private. Public activation requires
   production TLS.

Run `bash install.sh` after an interruption. It shows the backup inbox and the
recorded session. Enter stops. Select the offered action to continue a new
installation, resume preparing a recovery, restart an interrupted import from
the same backup, or return to activation. The installer records the
configuration path for new installation sessions. Older sessions without a
recorded path use the default configuration path or accept the original
`--config FILE` argument.

Keep the selected set in place until completion. An interrupted import retries
with a clean **new target** database while the web gate is closed. This flow
refuses existing Mautic installations outside the recorded session.

Host recovery preserves the instance ID, domain, SQL contents, application
configuration, secrets used by Mautic, plugins, and media. It recreates the
managed system configuration and obtains a certificate for the destination.
It omits cache, logs, and the original installation credential email. An
archived installer configuration, plugin registry record and required
credentials must be present. The administrator configured in the installer
snapshot must still exist as an administrator in the saved database. DNS and
external mail services keep their own state. The roadmap tracks live recovery
validation.

## Destination checks

A new recovery refuses a detected Mautic application path or an existing
managed database for the selected instance. The installer reports each
detected conflict before provisioning. If the installed MariaDB client
cannot check the schema, recovery stops. The recorded recovery can resume
with its own application path and database on the same host.

The installer uses the domain and PHP version from the backup. It preserves
the backed-up mailer and SNS values, including settings entered in Mautic
manually, and copies optional installer AWS secrets when present. The
private application is checked before activation. DNS and SNS subscriptions remain external to
the restore.
