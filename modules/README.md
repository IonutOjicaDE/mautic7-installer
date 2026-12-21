# Module manifest

`manifest.conf` defines execution order as `ID|filename|gate|dependencies`.
Gates are `always`, `tls`, `ses` and `sns`. Disabled dependencies are skipped.
Enabled modules are mandatory and failures stop the run.

Each module implements `check`, `apply` and `verify` through the common
dispatcher. Read-only actions must not create persistent files. The orchestrator
checks dependencies before applying a module; standalone invocation must also
enforce its own prerequisites.

- `--module ID` applies one module after verifying dependencies.
- `--from ID` verifies earlier enabled stages before continuing.
- `--resume` rechecks recorded state before applying changes.
- `--check` validates configuration, module availability and initial checks.
- `--status` reports markers and live verification where available.
- `--plan` lists availability and markers.

See [module contracts](../docs/MODULES.md) for policy and
[ROADMAP.md](../docs/ROADMAP.md) for authoritative implementation status.
