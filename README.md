# Mautic 7 Installer
Modular Bash provisioning for fresh Debian 13 VPS (Hetzner reference environment).

**Status: v0.3.0, group A implemented (4/36 modules), not a production installer.** Groups B–F are pending; the orchestrator refuses to apply missing required modules. No production installation has been tested.

## Usage
Review code before executing as root; use a root-owned checkout with non-writable ancestors (e.g. `/opt/mautic-installer`). Never run an unreviewed download as root.

```bash
bash install.sh --list
# Prepare a private config from the example and replace artifact placeholders.
install -d -m 700 /etc/mautic-installer/instances/demo
install -m 600 install.conf.example /etc/mautic-installer/instances/demo/install.conf
# Edit config before the following commands.
bash install.sh --instance demo --plan
bash install.sh --instance demo --status
```
With a valid config on a fresh, suitable Debian 13 host, group A may be executed separately:

```bash
bash modules/a10-preflight.sh check --instance demo --config /etc/mautic-installer/instances/demo/install.conf
for id in a10 a20 a30 a40; do bash install.sh --instance demo --module "$id" || break; done
```

The first command is read-only. The loop records verified state and generates two private credentials. See [group A policy](docs/MODULES.md#group-a-policy).

Default action is full installation; it is deliberately blocked until required modules exist. Actions: `--check`, `--resume`, `--module ID`, `--from ID`; `--config FILE` overrides the default private config path. See [manifest semantics](modules/README.md).

## Tests
In a disposable Linux environment as root: `bash tests/smoke.sh`, `bash tests/test-orchestrator.sh`, and `bash tests/test-group-a.sh`. No provisioning: tests use private temporary directories, fake modules or simulated host probes. CI workflow is provided but has not run on GitHub.

See [architecture](docs/ARCHITECTURE.md), [module contracts](docs/MODULES.md), [roadmap](docs/ROADMAP.md), [library API](lib/README.md). References: [Mautic 4](https://github.com/IonutOjicaDE/mautic4-installer), [Mautic 5](https://github.com/IonutOjicaDE/mautic5-installer), [application fork](https://github.com/IonutOjicaDE/mautic).
