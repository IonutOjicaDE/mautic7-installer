# Plugin deployment policy (Group D v0.6.0)

**Default:** filesystem queue transport is active from the first Mautic 7 installation.
Both pinned plugins in `config/plugins.json` are enabled by default, independently
of `ENABLE_SES`. SES configuration requires the `amazon-ses` plugin.
The default example enables SES and SNS; config values control their actual setup.

## Extending the registry

Add an entry to the `plugins` array in `config/plugins.json`. The registry uses
schema 2. Each enabled entry is installed in dependency order. For example,
the following entry contains illustrative values that must be replaced with
reviewed values.

```json
{
  "id": "example",
  "enabled": true,
  "repository": "example-owner/example-plugin",
  "commit": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "directory": "ExampleBundle",
  "bundle_version": "1.2.3",
  "depends_on": ["filesystem-queue"],
  "mautic_majors": [7]
}
```

`repository` is a GitHub owner/repository pair. `commit` is a full lowercase
Git SHA. IDs, repositories and bundle directories must be unique. Dependencies
must be enabled and cycles are rejected. An empty `mautic_majors` list means
compatibility is unknown; a populated list is checked against the selected
Mautic major. These declarations require owner review.

Run `bash plugins.sh --sources --mautic-version=7.0.0` to validate the registry
and fetch the pinned sources for metadata checks. Add `--require-ses` when
SES is enabled. The interactive review offers field corrections and asks for
confirmation before saving. Without a terminal, invalid input stops the run.
Interactive installation also offers review before host changes when Git and
Python are available. `--check` remains read-only.

The installer verifies the fetched commit, bundle version and Composer metadata
before publication. Review plugin code and dependencies before selecting it:
pinning identifies code and does not establish that it is safe. Plugins must
be compatible with the locked Mautic artifact; no Composer dependency resolution
or plugin-specific configuration is performed automatically. The filesystem
queue remains required. Disabling or removing an already installed plugin and
changing an installed pin require manual review and migration.

## Default locked sources

| Plugin | Version | Pinned commit | Installed directory |
|---|---|---|---|
| wieslawgolec/plugin-filesystem-queue | 1.1.0 | 5e9019d070dcc7f78568547a8b19b337b7ebe2f2 | plugins/FileSystemQueueBundle |
| pm-pmaas/etailors_amazon_ses | 1.0.46 | e9d96d68a48846257fd674afeafdb8bc9aac649f | plugins/AmazonSesBundle |

`d20` retrieves the exact commit via HTTPS Git, verifies Git object identity,
checks archive paths/types, publishes root-owned non-writable source and stores
its content digest. Staging is beside the destination for atomic publication.
If publication was interrupted before recording both markers, the installer
fetches the pinned commit again and adopts the existing directory only when its
validated content digest matches. Recovery requires Git access. An existing
unrecognized directory is **never overwritten**.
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

When multiple instances share an SES account and region, their combined
traffic can exceed the account quota. This limitation is accepted for the
current implementation. Before enabling multiple instances, operators must
choose a method to limit aggregate traffic, such as allocating per-instance
rate budgets within the shared quota or using a shared rate limiter. Also
account for the daily sending quota and other senders using the same account.
The installer does not coordinate these limits across instances.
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
