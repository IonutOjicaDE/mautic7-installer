# Mautic 7 Installer
Modular Bash provisioning for fresh Debian 13 VPS (Hetzner reference environment).

**Status: foundation v0.2.0, not a production installer.** All 36 provisioning modules are pending. The orchestrator refuses to apply missing modules. No production installation has been tested.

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
Default action is full installation; it is deliberately blocked until required modules exist. Actions: `--check`, `--resume`, `--module ID`, `--from ID`; `--config FILE` overrides the default private config path. See [manifest semantics](modules/README.md).

## Tests
In a disposable Linux environment as root: `bash tests/smoke.sh` and `bash tests/test-orchestrator.sh`. No provisioning; the latter uses fake modules in a private temporary directory. CI workflow is provided but has not run on GitHub.

See [architecture](docs/ARCHITECTURE.md), [module contracts](docs/MODULES.md), [roadmap](docs/ROADMAP.md), [library API](lib/README.md). References: [Mautic 4](https://github.com/IonutOjicaDE/mautic4-installer), [Mautic 5](https://github.com/IonutOjicaDE/mautic5-installer), [application fork](https://github.com/IonutOjicaDE/mautic).
