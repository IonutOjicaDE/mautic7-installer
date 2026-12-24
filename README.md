# Mautic 7 Installer

Modular Bash provisioning for Debian 13 VPS hosts. The installer uses a
verified full Mautic 7 release artifact and a root-controlled checkout.

**Implementation status and release gates** are maintained in
[docs/ROADMAP.md](docs/ROADMAP.md). All 36 module scripts exist. Live
end-to-end acceptance and production approval remain pending.

## Preparation

Review the code before running it as root. Use a root-owned checkout with
non-writable ancestors, such as `/opt/mautic-installer`. Runtime accounts need
read access to the helper scripts. Verify SSH key access and console recovery
before configuring the firewall.

```bash
bash install.sh --list
install -d -m 700 /etc/mautic-installer/instances/demo
install -m 600 install.conf.example /etc/mautic-installer/instances/demo/install.conf
# Edit the private configuration and supply independently verified pins.
bash install.sh --instance demo --plan
bash install.sh --instance demo --check
bash install.sh --instance demo --status
```

On a new host the installer displays `/root/mautic-restore/` and asks before
starting an installation without a backup. Copy a complete backup set there
and run `bash install.sh` to choose it and recover privately. See
[new-server recovery](docs/RESTORE.md#recover-on-a-new-server).

The example contains placeholders. Supply the verified artifact and Composer
hashes and the Sury keyring hash. Configure SMTP credentials and an S/MIME
certificate when encrypted credential delivery is enabled. SES credentials
are separate and required when SES is enabled. See [finalization](docs/FINALIZATION.md). Never commit
secrets. Set `SSH_KEY_ACCESS_CONFIRMED=yes` only after a separate key login
and recovery access have been verified.

## Execution

`--check` performs initial checks. `--plan` lists availability and markers.
`--status` checks recorded state. Run `bash install.sh` to see the backup
inbox and the existing session. Choose the offered start or continuation
explicitly. Enter stops. A completed installation cannot be applied again.
Read-only inspection remains available.

The installer targets Debian 13 but does not check the OS version. It still
checks required commands, resources, network and service conflicts. Without a
running session it refuses existing Mautic directories in the managed layout
and recognizable installations in common locations. Other custom locations
must be checked by the operator.

See [module contracts and policies](docs/MODULES.md),
[manifest semantics](modules/README.md), [architecture](docs/ARCHITECTURE.md)
and [library API](lib/README.md).

## Operations and testing

See [plugins](docs/PLUGINS.md), [workers and timers](docs/GROUP-E.md),
[backup consistency](docs/BACKUP-CONSISTENCY.md), [restore](docs/RESTORE.md),
[Manual package maintenance](docs/PHP-UPDATES.md) and [finalization](docs/FINALIZATION.md).

The [CI workflow](.github/workflows/bash-tests.yml) defines isolated Bash,
ShellCheck, Bats, Python and PHP checks. Run provisioning tests in a disposable
Linux environment. Live Debian, Mautic, TLS, systemd and SES acceptance remain
release gates in the roadmap.
