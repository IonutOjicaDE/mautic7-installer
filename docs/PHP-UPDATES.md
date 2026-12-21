# PHP updates

The host timer `mautic7-php-updates.timer` checks daily for newer Sury packages
for PHP versions recorded in managed instance snapshots. It refreshes APT
metadata, checks the managed Sury source and keyring, and reports exact package
versions. Debian security updates remain automatic. PHP updates require an
administrator's approval. Automatic reboot remains disabled.

## Review and approve

Run from the trusted installer checkout on the VPS.

```bash
sudo bash php-update.sh --check
sudo bash php-update.sh --approve SHA256_FROM_REPORT
```

Approval recomputes the plan and rejects a changed fingerprint. The APT
simulation must contain only approved packages and no removals. The update
checks installed versions, PHP extensions, FPM configuration and service state,
and each managed Mautic instance's login, workers and console. FPM restarts
can briefly interrupt all instances using that PHP version.

If installation or verification fails, inspect the APT and systemd logs and
repair the problem manually. Once the approved versions are installed, run
`sudo bash php-update.sh --verify` to repeat verification. The monitor refuses
further approvals while an earlier update remains unverified. There is no
automatic downgrade or reboot.

## Optional email

Set `SEND_PHP_UPDATE_EMAIL=yes` in the installation configuration. This
requires `ENABLE_SES=yes`, `EMAIL_RECIPIENT`, `MAUTIC_ADMIN_EMAIL` and the
instance's SES credentials. The first opted-in instance supplies the SES
identity for the host. Further opted-in instances must use the same recipient.
The report contains package versions, the fingerprint and the SSH approval
command. No credentials are included.

The host records each notification attempt by fingerprint. An unchanged plan
does not generate another email. After an ambiguous SES failure, inspect SES
logs before manually removing the corresponding `notified-SHA256` record in
`/var/lib/mautic-installer/_host/php-updates` to permit a retry.

Authenticated approval through `mautic-commands` remains a future integration.
See the A-08 backlog in `docs/ROADMAP.md`.
