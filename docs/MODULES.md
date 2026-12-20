# Module contracts
Proposed manifest; implementation pending. Each ID has an executable `modules/ID-name.sh`, supports `check`, `apply`, `verify`, and receives explicit config/instance paths. `check` validates prerequisites; `verify` tests desired state (0 satisfied, 10 not satisfied, 20 verification error). `apply` returns 0 on success; nonzero stops required steps. The orchestrator calls check, verify, apply if needed, verify again. Standalone invocation must enforce the same checks and lock. Read-only modes must not create persistent files. Inputs and side effects are limited to the responsibility below; module-specific details live next to code only when needed. Optional modules are skipped when disabled, not treated as verified installations.

| ID/name | Preconditions | Verified postconditions |
|---|---|---|
| a10-preflight | root privileges; OS readable | Debian 13, resources, network, conflicts assessed; no mutation |
| a20-load-configuration | config supplied | allowed keys loaded and defaults resolved |
| a30-validate-configuration | a20 | valid domain, paths, instance, artifact and feature settings |
| a40-generate-secrets | a30; writable private config path | required secrets exist securely; reused on rerun |
| b10-system-update | APT available; fresh host approved | package update completed; reboot need recorded |
| b20-base-packages | b10 | required utilities installed |
| b30-ssh-security | verified key access | sshd config valid; intended auth policy active |
| b40-firewall | b30; SSH port known | SSH preserved; HTTP/S allowed as required |
| b50-install-nginx | b20; no conflicting listener | nginx installed, enabled, active; nginx -t succeeds |
| b60-install-mariadb | b20; no conflicting DB | MariaDB active, local-only, admin socket works |
| b70-install-php | b20; supported package source | selected CLI/FPM versions installed and active |
| b80-install-php-imap | b70 | IMAP loaded in selected CLI and FPM |
| b90-configure-php-fpm | b70; b80 | managed base config valid, FPM active |
| c10-install-composer | b70 | pinned verified Composer available if needed |
| c20-create-system-user | b20 | dedicated account/group, private runtime paths, pool identity |
| c30-create-database | b60; a40 | instance schema/user/grants; app credentials tested |
| c40-deploy-mautic | c20; approved artifact | verified artifact extracted; correct version/layout |
| c50-configure-nginx | b50; b90; c20; c40 | instance pool and vhost valid; restricted paths; local HTTP check |
| c60-install-tls | c50; public DNS and HTTP reachable | intended certificate active; renewal configured |
| c70-initialize-mautic | c30; c40; c50; c60 if enabled | CLI installation successful; schema/config and admin login path verified |
| c80-set-permissions | c70 | code not writable by runtime; writable data and private config validated |
| d10-configure-mautic | c80 | supported preferences applied and checked |
| d20-install-plugins | c80; reviewed locked artifacts | configured compatible plugins installed; no unreviewed dependency update |
| d30-configure-amazon-ses | d10; SES credentials | configured transport; controlled test if enabled |
| d40-configure-sns | d20/d30; compatible integration | authenticated webhook and test notification verified |
| d50-configure-rate-limiter | d30 | global rate policy configured; validated under concurrency |
| e10-configure-messenger | d10; rate policy if SES | selected transport workers active with bounded retries |
| e20-configure-timers | c80; e10 as needed | instance timers enabled; overlap prevention |
| e30-configure-backups | c80; backup target | backup job active; initial backup integrity checked |
| e40-configure-logrotate | logs defined | rotation policy validates |
| e50-configure-monitoring | core services active | health probe and notification path checked |
| e60-unattended-upgrades | b10 | security update policy enabled; no unmanaged major app upgrades |
| f10-security-check | enabled preceding modules | permissions, listeners, HTTP restrictions, dependency audit verified |
| f20-health-check | f10 | application, database, FPM, TLS and enabled services healthy |
| f30-cleanup | f20 | temporary downloads removed; state/logs/recovery secrets retained |
| f40-installation-summary | f20; f30 | redacted summary; optional encrypted credential email outcome recorded |

## Ordering rules
Manifest order is deterministic; dependencies checked independently. Preflight/config phases share no implicit shell globals. TLS-disabled mode is a test-only proposal; production requires valid TLS. SES/SNS modules require explicit opt-in. Composer module is optional for prebuilt artifacts; CI must still audit dependencies. Module-specific check/verify must distinguish drift from errors. Never automatically delete an existing instance or rotate passwords on rerun.
