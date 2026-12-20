# Roadmap
## Done
- Static preliminary inventory/review of Mautic 4/5 installers; Mautic 6 repository empty at review. Mautic 4 reproducibility reported by owner, not independently retested.
- Owner approved architecture decisions in conversation, except password delivery by email must remain available.
- Initial compact design draft prepared (this bundle).

## Next
1. Initialize GitHub repository `IonutOjicaDE/mautic7-installer` with GPL-3.0; import and review design docs.
2. Resolve open decisions below, finalize config schema and module invocation/exit semantics.
3. Implement common Bash library, manifest, state handling and orchestrator with unit tests; no provisioning until those tests pass.
4. Implement modules by dependency group A–F, using targeted legacy references; test each in a disposable Debian VM.
5. Integrate verified Mautic artifact; end-to-end tests, failure/resume, rerun, reboot and restore tests.
6. Test on clean Hetzner Debian 13 VPS; release only after acceptance gates.

## Open decisions / evidence needed
- Repository access: initial API lookup returned 404; not created or modified by assistant.
- PHP 8.5/IMAP package availability and source trust on Debian 13; prove fallback path.
- Exact application artifact, docroot, Composer audit and PHP support; separate backport branch is not yet validated.
- Confirm optional credential email recipient policy, encrypted archive format, separate passphrase delivery, and which credentials may be sent.
- Confirm SSH bootstrap/access recovery, TLS test mode, offsite backup target/retention, DNS/SES/SNS integration inputs.
- Check exact Mautic 7 CLI parameters, Messenger transports and plugin compatibility against chosen release.
- Decide whether optional Adminer is required for first release and how to restrict access.

## Test status
No Bash implementation, CI runs, Composer execution or VPS tests in this design phase. Do not infer completion from a proposed contract.
