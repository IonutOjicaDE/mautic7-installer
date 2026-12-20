# Changelog
## 0.4.0 — Group B
- Implement b10–b90 with guarded host preparation; b30 verifies manually hardened key-only SSH, b40 refuses unknown firewall rules.
- Install Nginx, local MariaDB, versioned PHP and IMAP through signed Sury APT; require initial keyring checksum, distinguish PHP 8.5 built-in OPcache. Preserve existing PHP versions.
- Manage only a dedicated FPM INI drop-in; validate, restart and recover newly created config on failure. Extend configuration, tests and CI. No real VPS provisioning.

## 0.3.0 — Group A
- Implement a10–a40 and shared group-A checks; retain the v0.2.0 dispatcher and manifest.
- Read-only OS, resource, route, listener and configuration checks. Generate two instance credentials; reject unsafe paths, malformed secrets and credential loss after verified installation.
- Add isolated tests and CI step. No production provisioning or GitHub CI run.

## 0.2.0 — Foundation
- Include common library v0.1.0, ordered manifest, orchestrator, isolated tests and CI workflow.
- Refuse incomplete provisioning; no actual installation modules implemented.
