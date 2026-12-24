# Manual package maintenance

After initial provisioning, Debian, PHP and application upgrades are operator
initiated. The installer
disables periodic APT index checks, automatic downloads, and unattended
upgrades on a fresh host. It does not schedule package version monitoring
or send update notifications.

During installation and fresh-host recovery, b10 runs `apt-get update`
followed by `apt-get upgrade` before installing prerequisites. Subsequent
prerequisite installation stops if the transaction would change an existing
package version. Composer security auditing in c40 remains mandatory.

Schedule manual package maintenance outside backup, recovery and provisioning
windows. Use the operating system package manager directly.
