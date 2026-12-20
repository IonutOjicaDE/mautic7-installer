# Changelog
## 0.3.0 — Group A
- Implement a10–a40 and shared group-A checks; retain the v0.2.0 dispatcher and manifest.
- Read-only OS, resource, route, listener and configuration checks. Generate two instance credentials; reject unsafe paths, malformed secrets and credential loss after verified installation.
- Add isolated tests and CI step. No production provisioning or GitHub CI run.

## 0.2.0 — Foundation
- Include common library v0.1.0, ordered manifest, orchestrator, isolated tests and CI workflow.
- Refuse incomplete provisioning; no actual installation modules implemented.
