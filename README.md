# Mautic 7 Installer
Modular, reproducible Bash provisioning for a fresh Debian 13 VPS (Hetzner reference environment).

**Status:** design draft; no executable installer yet. Do not use in production.

## Proposed interface
`./install.sh [--config FILE] [--check | --plan | --status | --list | --resume | --module ID | --from ID]`

The default action installs one instance. Standalone modules use the same validated configuration and state directory. See [architecture](docs/ARCHITECTURE.md), [module contracts](docs/MODULES.md) and [roadmap](docs/ROADMAP.md).

References: [Mautic 4 installer](https://github.com/IonutOjicaDE/mautic4-installer), [Mautic 5 installer](https://github.com/IonutOjicaDE/mautic5-installer), [application fork](https://github.com/IonutOjicaDE/mautic).

License target: GPL-3.0 (repository license to be added at initialization).
