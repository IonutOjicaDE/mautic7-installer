# Group F finalization (v0.8.0)

## Operation

- `f10` requires production TLS, existing verified SSH/firewall/permissions, installed plugins, systemd workers/timers and monitoring. It does **not** make any changes.
- `f20` checks CLI migrations, local login, workers, and a valid initial backup. If the backup directory is empty, it invokes the Group E backup utility once. It does **not** claim a tested restore, external DNS reachability or SNS delivery.
- `f30` deletes only root-owned, mode-0600 orphan atomic `.tmp.*` files directly inside the instance's private installer state directory. It does not recursively remove directories, queue files, backups, secrets or generic `/tmp` files.
- `f40` writes a redacted summary and enables the existing public Nginx gate. Enabled credential delivery is attempted first. The summary and public activation are withheld if sending fails.

## Recovery after an interruption

On first activation, `f40` verifies the summary, the email outcome and local
health before recording `f40.verified`. It publishes the public `live` marker
with a same-directory atomic rename before recording the completed installation session. If the run stops
after recording `f40.verified` but before publishing `live`, `--resume`
rechecks the prepared state before publishing it. If the rename already
committed, further installation is refused. Inspect the active instance manually. Before activation, resume reuses a
matching SMTP receipt. Keep the receipt and intent even when the public gate is
still closed.

A stopped atomic write can leave a root-owned mode-0600 `.tmp.*` file in the
instance state directory. A recorded `f30` stage then stops the early
`--resume` verification. With the f20 prerequisites healthy, run:

```bash
sudo bash install.sh --instance INSTANCE_ID --module f30
sudo bash install.sh --instance INSTANCE_ID --resume
```

Pass the same `--config` path to both commands when using a non-default
configuration. If the targeted cleanup rejects an entry, retain it for manual
review. A symlink, directory, hard-linked file or file with unexpected
ownership or mode requires review.

## Recover a missing c80 marker on an active instance

```bash
sudo bash install.sh --instance INSTANCE_ID --module c80
```

For a fresh installation with a non-default configuration, pass the original
`--config` path. Recovery from a backup uses the configuration recorded by the
installer for that recovery.

The command takes the host lock and verifies activation, web and TLS
configuration, sealed application permissions, and the private login probe.
It recreates only a missing `c80.verified` marker. A valid marker is retained.
A malformed marker or failed verification stops the repair. The public gate
and application permissions stay as they were.

## Encrypted credential email

Configure `SEND_PASSWORD_EMAIL=yes`, `EMAIL_RECIPIENT`, `SMTP_HOST`,
`SMTP_PORT`, `SMTP_SECURITY` and `SMTP_FROM`. Use `starttls` (usually port
587) or `tls` (implicit TLS, usually port 465). The server must support
authentication and present a trusted certificate matching its hostname.
SMTP is independent of Mautic's SES integration.

Provide `SMTP_USERNAME` and `SMTP_PASSWORD` as separate single-line,
root-owned mode-0600 files in
`/etc/mautic-installer/instances/INSTANCE_ID/secrets/`. Use a secure editor or
the existing `mi_secret_create` stdin interface. Keep credentials out of the
configuration file and shell history.

Install the recipient's **public S/MIME certificate** at
`/etc/mautic-installer/instances/INSTANCE_ID/recipient-cert.pem`, owned by root,
mode `0600`. The certificate must identify the exact recipient and remain
valid for at least 7 days. Keep the decryption private key on the recipient's
device.

`f40` encrypts the credential text with OpenSSL CMS before creating the email.
It passes the encrypted payload and SMTP credentials through stdin to the
Python SMTP bridge. Passwords are excluded from shell arguments, email in
clear, Git and installer logs. Decrypt the `credentials.p7m` attachment with
an S/MIME-capable mail client holding the matching private key.

**Crash-safe refusal:** an `f40-email-intent` marker is persisted before the
SMTP request and `f40-email-receipt` after SMTP acceptance. If interruption or
an SMTP error leaves intent without receipt, the installer refuses to resend
automatically because delivery could have succeeded. The receipt means SMTP
acceptance, which does not establish inbox delivery. Existing SES intent and
receipt markers retain their meaning and do not trigger a new send.
For an existing configuration with `SEND_PASSWORD_EMAIL=yes`, supply the new
SMTP settings and secret files before running the installer again. Existing
matching receipts prevent a resend; an intent without a receipt still blocks.

## Manual reconciliation after an ambiguous send

1. Stop concurrent installer runs for the instance. Keep the public gate closed.
   Identify the private state directory `/var/lib/mautic-installer/INSTANCE_ID` and inspect the ownership,
   permissions and existence of `f40-email-intent` and `f40-email-receipt`.
   Do not print secrets or delete state to force a rerun.
2. Check the recipient's inbox and the SMTP server's delivery logs for the
   sender, recipient and attempt time. For older SES attempts, check the SES
   event destination if configured. A missing event alone does not establish
   non-delivery.
3. If acceptance is positively confirmed for this attempt, record the evidence
   and operator approval in a separate root-only incident record. After
   checking the intent matches the intended recipient and certificate, an
   authorized root operator may copy the intent to the receipt with mode 0600
   and root ownership. This acknowledges the verified acceptance. Re-run
   `--check` and then run `--resume` to revalidate before activation.
4. If non-acceptance is positively confirmed, record the evidence and obtain
   explicit operator authorization for a retry. Preserve the intent in the
   root-only incident record, then remove only that intent after confirming
   the receipt is absent. Recheck the recipient certificate and sender before
   resuming. The next run makes one new send attempt.
5. If the result remains unknown, leave the markers intact and do not retry.
   Investigate with the mail administrator. If credentials may have been
   exposed, rotate them through the supported application and database
   procedures and deliver replacement credentials through an approved secure
   channel. Verify the application and its stored credentials before any
   further finalization. Do not mark an unverified send as accepted.

Keep incident evidence and credentials separate. Never put passwords, AWS keys,
or decrypted attachments in command arguments, logs or the incident record.

For `SEND_PASSWORD_EMAIL=no`, the installer records the disabled decision without transmitting secrets. Changing the option or recipient after finalization requires an explicit operator-managed procedure; no automatic rotation/re-mailing.

## Known limitations and acceptance gate

Isolated checks are available. Live provisioning, restored backups, SES/SNS events, remote TLS and production acceptance remain unverified. `f10`/`f20` are **local health checks** and cannot prove external access, delivery, traffic quotas, no duplicates, or long-term queue durability. A separate disposable-VM test and controlled Hetzner acceptance remain necessary before using on a live VPS. See [ROADMAP.md](ROADMAP.md) for current status.
