# Roadmap
## Done
- Static preliminary inventory/review of Mautic 4/5 installers; Mautic 6 repository empty at review. Mautic 4 reproducibility reported by owner, not independently retested.
- Owner approved architecture decisions in conversation, except password delivery by email must remain available.
- Initial compact design draft prepared.
- Common Bash library v0.1.0 and orchestrator foundation v0.2.0 implemented; manifest includes 36 planned modules. Local isolated smoke tests passed (53 library and 31 orchestrator checks).

- Group A v0.3.0 implemented (4/36 modules); 76 isolated checks passed with simulated host probes and real private config/state/secret handling.

- Group B v0.4.0 implemented (13/36 modules total; b30 is a manual SSH bootstrap gate); 72 isolated mock provisioning checks passed (232 checks including regressions). PHP 8.5 OPcache built in; Sury keyring trust and live package/daemon compatibility still require target verification.

## Next
1. Initialize GitHub repository `IonutOjicaDE/mautic7-installer` with GPL-3.0; import and review design docs.
2. Resolve open decisions below, finalize config schema and module invocation/exit semantics.
3. Review foundation; run ShellCheck/Bats and GitHub Actions. No production provisioning yet.
4. Implement remaining modules by dependency group C–F, using targeted legacy references; test each in a disposable Debian VM.
5. Integrate verified Mautic artifact; end-to-end tests, failure/resume, rerun, reboot and restore tests.
6. Test on clean Hetzner Debian 13 VPS; release only after acceptance gates.

## Open decisions / evidence needed
- Repository access: initial API lookup returned 404; not created or modified by assistant.
- PHP 8.5/8.4 and IMAP Sury APT candidates, independently verified keyring SHA-256, live PHP/FPM/IMAP on Debian 13; no automatic PECL fallback.
- Exact application artifact, docroot, Composer audit and PHP support; separate backport branch is not yet validated.
- Confirm optional credential email recipient policy, encrypted archive format, separate passphrase delivery, and which credentials may be sent.
- Validate manual SSH bootstrap/access recovery and UFW behavior on Hetzner; decide whether transactional opt-in SSH hardening should be implemented later. Confirm TLS test mode, offsite backup target/retention, DNS/SES/SNS inputs.
- Check exact Mautic 7 CLI parameters, Messenger transports and plugin compatibility against chosen release.
- Decide whether optional Adminer is required for first release and how to restrict access.

## Test status
Bash syntax and local isolated smoke tests passed. No GitHub CI runs, ShellCheck/Bats runs, Composer execution or Debian 13/Hetzner provisioning tests. Groups A–B implemented; 23 remaining modules are pending. APT, systemd, SSH, firewall and PHP probes were simulated in B tests. Real systemd/Hetzner provisioning remains untested.
