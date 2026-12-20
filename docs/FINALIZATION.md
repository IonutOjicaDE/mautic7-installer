# Group F finalization (v0.8.0)

## Operation

- `f10` requires production TLS, existing verified SSH/firewall/permissions, installed plugins, systemd workers/timers and monitoring. It does **not** make any changes.
- `f20` checks CLI migrations, local login, workers, and a valid initial backup. If the backup directory is empty, it invokes the Group E backup utility once. It does **not** claim a tested restore, external DNS reachability or SNS delivery.
- `f30` deletes only root-owned, mode-0600 orphan atomic `.tmp.*` files directly inside the instance's private installer state directory. It does not recursively remove directories, queue files, backups, secrets or generic `/tmp` files.
- `f40` writes a redacted summary and enables the existing public Nginx gate. Enabled credential delivery is attempted first. The summary and public activation are withheld if sending fails.

## Encrypted credential email

Configure `SEND_PASSWORD_EMAIL=yes`, `EMAIL_RECIPIENT=recipient@example.com`, `ENABLE_SES=yes` and the AWS credentials for direct SES API delivery. Install the recipient's **public S/MIME certificate** at `/etc/mautic-installer/instances/INSTANCE_ID/recipient-cert.pem`, owned by root, mode `0600`, in the private instance directory. The certificate must identify the exact recipient and remain valid for at least 7 days. The decryption private key must stay on the recipient's device, not on the VPS. Sender address is `MAUTIC_ADMIN_EMAIL`; both sender and recipient may need verification in an SES sandbox account.

`f40` encrypts the credential text with OpenSSL CMS before creating the email. It passes the encrypted payload and AWS credentials through stdin to an unprivileged PHP AWS SDK bridge. No passwords appear in shell arguments, email body in clear, Git or installer logs. The email contains a `credentials.p7m` S/MIME attachment; decrypt using an S/MIME-capable mail client holding the matching private key.

**Crash-safe refusal:** an `f40-email-intent` marker is persisted **before** the SES request and `f40-email-receipt` is persisted after API success. If interruption or an SES error leaves intent without receipt, the installer refuses to resend automatically because delivery could have succeeded. Review SES events manually. The receipt means SES API acceptance, not proof of inbox delivery.

For `SEND_PASSWORD_EMAIL=no`, the installer records the disabled decision without transmitting secrets. Changing the option or recipient after finalization requires an explicit operator-managed procedure; no automatic rotation/re-mailing.

## Known limitations and acceptance gate

These scripts have only syntax and static contract checks, not end-to-end provisioning, restored backups, actual SES/SNS events, remote TLS probes or production acceptance tests. `f10`/`f20` are **local health checks** and cannot prove external access, delivery, traffic quotas, no duplicates, or long-term queue durability. A separate disposable-VM test and controlled Hetzner acceptance remain necessary before using on a live VPS.
