# Plugin deployment policy (Group D v0.6.0)

**Default:** filesystem queue transport is active from the first Mautic 7 installation.
Both pinned plugins in `config/plugins.json` are installed. This is intentionally
independent of `ENABLE_SES`; the queue continues to work when SES is disabled.
The default example enables SES and SNS; config values control their actual setup.

## Locked sources

| Plugin | Version | Pinned commit | Installed directory |
|---|---|---|---|
| wieslawgolec/plugin-filesystem-queue | 1.1.0 | 5e9019d070dcc7f78568547a8b19b337b7ebe2f2 | plugins/FileSystemQueueBundle |
| pm-pmaas/etailors_amazon_ses | 1.0.46 | e9d96d68a48846257fd674afeafdb8bc9aac649f | plugins/AmazonSesBundle |

`d20` retrieves the exact commit via HTTPS Git, verifies Git object identity,
checks archive paths/types, publishes root-owned non-writable source and stores
its content digest. An existing unrecognized directory is **never overwritten**.
No `composer update` occurs on the VPS; the upstream full-release Mautic artifact
must already contain required AWS SDK classes. A deployment cannot claim success
if Mautic plugin reload or cache refresh fails.

## Configuration and prerequisites

`d20` installs/registers the plugins. `d10` sets the three Mautic Messenger DSNs:

```text
filesystem://default/email
filesystem://default/hit
filesystem://default/failed
```

This targets the Mautic 7 project root's `var/queue/` directory, which the
isolated runtime user can write. The default must not be changed after messages
have been queued without an explicit migration/drain procedure.

`d30` configures the SES API DSN with `ratelimit=SES_RATE_LIMIT` (default 12,
account max 14), `batchmultiplier=10`, and 5/60 second connect/request timeouts.
The token bucket coordinates multiple workers **within one instance**; it is not
a cross-instance rate limiter. Group E owns systemd services/worker counts.
`d40` configures the allowed SNS topic ARN; it does not provision AWS resources.
`d50` checks that the pinned SES plugin implements shared file locking.

Create the following files with `0600` permissions under
`/etc/mautic-installer/instances/INSTANCE/secrets/` (root-owned `0700`):

- `SES_ACCESS_KEY_ID` — IAM access key ID authorized for SES sending.
- `SES_SECRET_ACCESS_KEY` — secret for the same key.
- `SNS_TOPIC_ARN` — exact SNS topic ARN (required if `ENABLE_SNS=yes`).

These are externally provisioned secrets, never committed to Git. Neither the
DNS name nor AWS region, IAM permissions, TLS endpoint or SNS subscription are
created automatically by Group D. The subscription HTTPS callback path is
`https://DOMAIN/mailer/callback`; external subscriptions/feedback are group F
end-to-end concerns.

Existing Mautic `config/local.php` settings are preserved by the PHP bridge.
It is executed as the dedicated runtime UID. Root writes the rendered config
atomically using the original group-readable mode (0640). No secret appears in
command-line arguments or logs. If a render or cache refresh fails after the
file was replaced, re-run the idempotent module only after inspecting the error.

## Operational notes

- Mautic core still owns campaign processing; this plugin changes Messenger
  storage/consumption, not the AWS API's throughput directly.
- The filesystem transport may requeue an email after a crash between external
  provider acceptance and local acknowledgement; exactly-once delivery is not
  guaranteed. SES also includes its own retry strategy.
- Existing PHP/Symfony messenger retry policies are **not** forcibly set to zero,
  because that could affect non-email messages; review the combined failure
  semantics before adding parallel workers.
- Do not activate the plugin's custom supervisor and native consumer for the
  same queue simultaneously. Group E will choose exactly one consumer policy.
- The base Mautic security-patched artifact must pass the locked Composer audit;
  the installer does not install missing dependencies dynamically.
- No live delivery tests or AWS writes are performed during Group D provisioning.
