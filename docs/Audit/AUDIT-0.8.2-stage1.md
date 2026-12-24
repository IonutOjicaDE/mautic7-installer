# Audit transversal 0.8.2 – Mautic 7 Installer

## 1. Sursa și domeniul verificării

| Parametru | Valoare |
|---|---|
| Repository | [IonutOjicaDE/mautic7-installer](https://github.com/IonutOjicaDE/mautic7-installer) |
| Branch | `main` |
| Commit | `ecd148adb5e3b144ca41b23c506061b29039657b` |
| Data commitului | 21.12.2026, 21:59 CET |
| Versiune în CHANGELOG | 0.8.1 – Audit |
| Audit curent | 0.8.2 |
| Directoare excluse | `/ignore` și `/.ignore` |
| Modificări efectuate | Niciuna |

Auditul urmărește incompatibilitățile dintre componente, regresiile și problemele de exploatare. Accesul local nu a fost disponibil; sursa utilizată este commitul GitHub indicat. Nu au fost utilizate arhivele vechi. Denumirea 0.8.2 desemnează auditul, nu o versiune confirmată a codului.

## 2. Structura auditului

| Grupa | Domeniu | Stare |
|---|---|---|
| A | Backup, restore, concurență, systemd și CI | Analizată |
| B | Orchestrator, dependențe, idempotency, resume și state management | Analyzed |
| C | Securitate, permisiuni, secrete și izolarea instanțelor | Analyzed |
| D | Mautic, PHP, Composer, plugins, SES/SNS și filesystem queue | Analyzed |
| E | Actualizări PHP, mentenanță, health monitoring și recuperare | Analyzed |
| F | Finalizare, documentație, acoperirea testelor și regresii | Analyzed |

## 3. Grupa A – Backup, restore, concurență și CI

**Rezultat:** 1 constatare P0 și 4 constatări P1.

### A-01. Funcții neimportate în mecanismul de restore

**P0 – Critic. Confirmat prin analiza codului.**

Fișiere analizate: `lib/restore-target.sh`, `lib/group-e-quiesce.sh` și `lib/group-e.sh`.

Restore utilizează `mi_e_wait_jobs` și `mi_e_queue_empty`, definite în `group-e-quiesce.sh`, fără ca biblioteca să fie încărcată prin lanțul de importuri.

```text
restore-target.sh
  ├── group-e.sh (import existent)
  └── group-e-quiesce.sh (import lipsă la momentul auditului)
```

**Impact:** după activarea `restore-in-progress`, accesul web poate fi blocat, iar restore-ul se poate opri cu `command not found`, necesitând intervenție manuală înainte de înlocuirea bazei de date.

**Corecție recomandată:** import explicit în `restore-target.sh`:

```bash
source "$MI_LIB_DIR/group-e-quiesce.sh" || return 1
```

Adăugarea unui test Bats care verifică disponibilitatea funcțiilor după încărcarea bibliotecilor de restore.

### A-02. Restore-ul între instanțe păstrează credențialele SES/SNS ale sursei

**P1 – Important. Confirmat prin analiza codului.**

Fișiere analizate: configurația restaurării, `lib/restore-target.sh`, `lib/group-d-payload.py` și `docs/RESTORE.md`.

| Parametru | Valoare după restore |
|---|---|
| Baza de date | Destinație |
| Utilizator DB | Destinație |
| Parolă DB | Destinație |
| Site URL | Destinație |
| Application secret | Sursă – intenționat |
| `mailer_dsn` | Sursă |
| SNS Topic ARN | Sursă |
| SES rate limit din DSN | Sursă |

**Impact:** instanța restaurată poate utiliza alt cont SES, altă limită de trimitere și altă configurație SNS decât destinația. Verificările grupei D pot detecta diferențe între configurația instalatorului și cea efectivă.

**Corecție recomandată:** separarea parametrilor aplicației de cei ai infrastructurii destinației. Înainte de activare trebuie verificate queue, SES, SNS și rate limit, inclusiv `ENABLE_SES=no`. Păstrarea configurației de email a sursei trebuie să fie o alegere explicită.

### A-03. Conflict între serializarea joburilor și mecanismul de backup

**P1 – Important. Confirmat logic; necesită test systemd real.**

Fișiere: `lib/group-e-job-run.sh` (34–44), `lib/group-e-quiesce.sh` (12–25), `lib/group-e.sh`.

Scenariu:

1. Segments update deține lock-ul; campaigns update așteaptă.
2. Backup-ul creează `backup-in-progress`.
3. Jobul aflat în așteptare obține lock-ul, detectează backup-ul și returnează `75`.
4. Systemd marchează jobul ca failed.
5. Backup-ul detectează starea failed și se întrerupe.

**Impact:** mecanismul de consistență poate provoca eșecul backup-ului.

**Corecție recomandată:** diferențierea jobului amânat intenționat de timeout-ul lock-ului și de eroarea reală. Nu se recomandă declararea globală a codului `75` drept succes, deoarece este folosit și pentru timeout.

### A-04. Coordonare incompletă între backup și operațiile administrative

**P1 – Important. Confirmat arhitectural.**

| Operațiune | Mecanism |
|---|---|
| Instalator | Host lock |
| Actualizare PHP | Host lock |
| Restore | Host lock + backup lock |
| Backup | Backup lock |
| Joburi Mautic | Instance job lock |
| Cereri web | Shared/exclusive request lock |

`php-update.sh --approve` poate începe în timpul unui backup. Verificarea actualizării poate eșua din cauza workerilor opriți și a accesului web blocat, deși pachetele au fost deja actualizate.

| Variantă | Avantaj | Dezavantaj |
|---|---|---|
| Verificarea semnalelor de mentenanță | Simplă | Nu elimină condițiile de cursă |
| Un singur lock global | Robust conceptual | Poate produce deadlock |
| Lock-uri ierarhizate, coordonate | Permite operații independente | Complexitate mai mare |

**Recomandare:** varianta a treia. La momentul auditului, modulul F lansa backup-ul inițial prin systemd cât timp instalatorul deținea host lock-ul. Dacă serviciul de backup ar încerca să obțină independent același lock exclusiv, cele două operații s-ar putea bloca reciproc.

### A-05. GitHub Actions eșuează înainte de testele de regresie

**P1 – Blocant pentru release. Confirmat prin logurile CI.**

[GitHub Actions – Run #50897728050](https://github.com/IonutOjicaDE/mautic7-installer/actions/runs/50897728050)

| Etapă | Rezultat |
|---|---|
| Checkout | Pass |
| Bash syntax | Pass |
| ShellCheck – restore | Pass |
| PHP syntax – restore | Pass |
| Bats – restore contracts | Fail |
| Restul testelor izolate | Neexecutate |

```text
bats: command not found
Process completed with exit code 127.
```

Runner: Ubuntu 26.04.1 LTS (`ubuntu-latest`).

The attached CI log confirms the same failure on commit
`9cd14dc5e03f20ebcc612cdf5f473e540c7bfa86`. The workflow exited 127 at
`bats tests/restore-templates.bats` and skipped the remaining suites.
Remediation lot 1 includes the dependency setup in
[`.github/workflows/bash-tests.yml`](../../.github/workflows/bash-tests.yml)
and a complete Linux CI run before closing C2 A-05.

**Corecție recomandată:** instalarea explicită a dependențelor CI.

```yaml
- name: Install test dependencies
  run: |
    sudo apt-get update
    sudo apt-get install -y bats shellcheck php-cli
```

Separarea verificărilor Bash, PHP și Python în joburi CI independente ar permite obținerea rezultatelor chiar dacă o categorie eșuează.

## 4. Group B – Orchestration, dependencies, idempotency and state

Group B was reviewed in the local checkout at `9cd14dc5e03f20ebcc612cdf5f473e540c7bfa86`. The diff from the Group A revision contains only audit documents. The audit status is tracked in the [roadmap](../ROADMAP.md).

**Result:** two P1 findings and two P2 findings. The failure paths in B-01 and B-02 and the call count in B-04 were checked with isolated Bash probes. B-03 is based on code inspection.

### B-01. A missing c80 marker blocks its own recovery on an activated instance

**P1.** With a valid public `live` marker present, `mi_c_control_status` requires `c80.verified`. Both the c50 web verification path and c80's own verification call this helper. If only `c80.verified` is missing, c50 verification fails while checking prerequisites for `--module c80`. Direct c80 apply also fails its check before the dispatcher can regenerate the marker. In the isolated probe, c80 verification returned 20 with the marker absent and 0 with it present under otherwise identical conditions.

**Acceptance criterion.** Provide a supported recovery path that verifies the sealed application and the activation state before recreating the missing marker. Keep malformed markers and invalid activation state as hard failures.

Evidence: [control status and c50](../../lib/group-c.sh#L431), [c80 check and verification](../../lib/group-c.sh#L675), [dispatcher order](../../lib/module.sh#L50), [dependency checks](../../install.sh#L182).

### B-02. c70 cannot resume if its completion record fails after successful initialization

**P1.** c70 records intent, runs the Mautic install, checks the initial configuration and schema, verifies migrations, then writes `c70.complete`. If that final write fails after the earlier steps succeed, the next run sees populated tables or an existing `local.php` without `c70.complete`. It returns 20 and classifies the instance as partial or unmanaged. The isolated probe failed only the completion write and observed an apply exit of 1 followed by a verify exit of 20.

**Acceptance criterion.** Provide a non-destructive reconciliation path that matches the saved intent to the configuration, database and migration state before recording completion. Keep the existing refusal for ambiguous or partial installations.

Evidence: [c70 verification and write order](../../lib/group-c.sh#L634), [module recovery contract](../ARCHITECTURE.md#execution).

### B-03. Plugin registry review blocks unrelated targeted repairs

**P2.** When Python is available, `--module` runs the Group D plugin registry review before validating the selected module or resolving its dependency tree. An invalid registry therefore blocks a non-interactive `--module b10` run even though b10 depends only on the initial Group A stages. Interactive runs may prompt for registry correction before reaching the requested module.

**Acceptance criterion.** A malformed registry still blocks a full install and targeted operations whose dependency tree requires d20. An independent targeted repair, such as b10, can proceed once its own checks pass.

Evidence: [registry review and selection order](../../install.sh#L74), [dependency resolution](../../install.sh#L127), [b10 and d20 manifest entries](../../modules/manifest.conf#L6).

### B-04. Dependency verification is repeated across a full run

**P2.** The orchestrator resets its verification cache for each queued module. It therefore reruns live checks for shared ancestors across stages, including later application and backup checks. With all 36 modules enabled, an isolated run of the production manifest and dependency functions counted 572 orchestrator-level `verify` calls through the main loop. That excludes the dispatcher checks and the preliminary recorded-state pass on resume. The probe measured call count only.

**Acceptance criterion.** Measure the cost on Debian 13 before changing verification policy. Any reduction must still detect prerequisite drift after stages that can change shared state.

Evidence: [verification cache and traversal](../../install.sh#L176), [per-stage reset and verification](../../install.sh#L208), [application and backup probes](../../lib/group-f.sh#L36).

**Verification limits.** Bash syntax passed for the installer, dispatcher, state library, shared and group libraries, all module scripts and the orchestrator test script. The orchestrator integration suite exited 77 at its root precondition under Git Bash. WSL had no installed distribution. ShellCheck, Bats and a Debian 13 provisioning run remain pending for Group B.

## 5. Group C – Security, permissions, secrets and instance isolation

**Result:** two P1 isolation findings, one P2 isolation limitation and one P2 credential-boundary finding. The review used the local checkout at `9cd14dc5e03f20ebcc612cdf5f473e540c7bfa86`. It covered web routing and activation, runtime identities and permissions, database grants, installer secrets, backup custody and finalization credentials.

### C-01. Duplicate hostnames can disrupt an existing instance

**P1.** Configuration validates the syntax of `DOMAIN` but does not check whether another instance owns the hostname. c50 publishes the vhost and reloads Nginx before checking which instance answers its HTTP probe. Nginx can accept the configuration with a duplicate-name warning and ignore one mapping. Depending on configuration order, the new vhost can take precedence over the existing one. The new instance's probe can then pass while the existing instance loses its route on that listener.

**Acceptance criterion.** Reject a conflicting hostname before publishing or reloading a vhost. Verify that a second provisioning attempt leaves routing for the existing instance intact.

Evidence: [domain validation](../../lib/config.sh#L33), [vhost publication and reload](../../lib/group-c.sh#L485), [HTTP probe](../../lib/group-c.sh#L459), [Nginx duplicate name handling](https://raw.githubusercontent.com/nginx/nginx/master/src/http/ngx_http.c).

### C-02. Pre-activation HTTP access trusts the whole host

**P2.** After c80 sets `ready`, Nginx allows loopback application requests before f40 sets `live`. Loopback identifies a local connection, so another instance's runtime on the same host falls within this trust boundary. The maintenance markers and Mautic's own authentication still apply.

**Acceptance criterion.** Establish which local identities may reach the application before activation. If that access is meant for installer probes only, verify that the probe works while other instance runtimes remain blocked.

Evidence: [routing and activation checks](../../lib/group-c.sh#L302), [c80 ready publication](../../lib/group-c.sh#L687), [f40 live publication](../../lib/group-f.sh#L213).

### C-03. The maintenance lock is accessible across instance accounts

**P1.** The control directory is mode `0755` and the managed `ready` file is mode `0644`. PHP requests and backup coordinate through an advisory lock on that file. On a local Linux filesystem, read access is sufficient to participate in the lock. An unrelated local process, including another instance's runtime, can therefore interfere with web availability or prevent backup from obtaining its lock. File contents remain protected against modification by those accounts.

**Acceptance criterion.** Restrict lock access to the target runtime and authorized maintenance processes. Verify effective access for two distinct instance accounts and preserve request draining during backup and restore.

Evidence: [control directory permissions](../../lib/group-c.sh#L42), [managed-file permissions](../../lib/group-b.sh#L70), [web guard](../../lib/group-c-web-guard.php#L2), [backup lock](../../lib/group-e-backup.sh#L84), [Linux flock semantics](https://man7.org/linux/man-pages/man2/flock.2.html).

### C-04. Finalization passes SMTP credentials through the application identity

**P2, credential boundary.** f40 reads the root-private SMTP credentials and passes them over stdin to the sender running under the same Unix identity as Mautic. The sender receives the SMTP password in cleartext locally; the S/MIME attachment is already encrypted and the SMTP session authenticates over TLS. The root-only file permissions cover storage. The sender's process is in the application identity's trust domain. Credential disclosure was not established.

**Acceptance criterion.** Run credential delivery under an identity distinct from the Mautic runtime, while preserving the encrypted attachment and TLS requirements.

**Disposition: accepted risk.** The owner accepted the shared identity for the one-time, pre-activation send on a fresh host. See the [C-04 decision](AUDIT-0.8.2-stage1-progress.md#lot-2--isolation-and-maintenance).

Evidence: [runtime identity helper](../../lib/group-c.sh#L76), [credential handoff](../../lib/group-f.sh#L147), [TLS and SMTP authentication](../../lib/group-f-email.py#L46).

**Scope and verification.** The code uses per-instance database grants and sealed application configuration. Local backup sets contain installer secrets and are intentionally unencrypted under the documented local-backup policy. Bash syntax passed for nine reviewed scripts. Four existing isolated SMTP tests passed with dummy credentials and mocked connections. The findings are based on source review. PHP, ShellCheck, Bats and live validation on a two-instance Debian 13 host remain pending. [Local backup policy](../BACKUP-CONSISTENCY.md#local-backup-sets).

## 6. Group D – Mautic, PHP, Composer, plugins, SES/SNS and filesystem queue

**Result:** three P1 findings and two P2 findings. The review used the local checkout at `9cd14dc5e03f20ebcc612cdf5f473e540c7bfa86` and selected files from the exact pinned plugin commits.

### D-01. Plugin dependencies are outside the deployment compatibility check

**P1.** c40 checks platform requirements and audits the base release lock. d20 publishes plugins separately. Its bundle check validates the version marker and accepts any JSON object as `composer.json`. A fixture declaring PHP 99 and a missing package passed that check. The pinned SES plugin declares both `aws/aws-sdk-php` and `aws/aws-php-sns-message-validator`. The current checks cannot establish whether the selected release supplies compatible, autoloadable versions. This can surface during plugin registration or during the first send or callback, depending on when the dependency is used.

**Acceptance criterion.** Verify required plugin dependencies and runtime compatibility against the exact release and selected PHP before activation. Keep Composer resolution off the target host.

Evidence: [c40 Composer checks](../../lib/group-c.sh#L288), [d20 bundle check](../../lib/group-d-plugin.py#L98), [pinned SES requirements](https://github.com/pm-pmaas/etailors_amazon_ses/blob/e9d96d68a48846257fd674afeafdb8bc9aac649f/composer.json), [pinned queue requirements](https://github.com/wieslawgolec/plugin-filesystem-queue/blob/5e9019d070dcc7f78568547a8b19b337b7ebe2f2/composer.json).

### D-02. Interrupted configuration publication can skip cache refresh on resume

**P1.** d10, d30 and d40 replace `local.php` before clearing the production cache. A normal command failure triggers rollback. An interruption that prevents cleanup can leave the new file in place without a completed cache refresh. Verification compares file values only. A Bash fixture representing that interrupted state returned 0 for both queue verification and apply, with no cache command. The effective queue, mailer or SNS configuration can remain stale until the application cache is refreshed.

**Acceptance criterion.** Reconcile an interrupted update before recording success. Verify the resumed process completes the cache refresh and confirms the effective configuration.

Evidence: [configuration inspection and publication](../../lib/group-d.sh#L154), [file comparison in the PHP bridge](../../lib/group-d-config.php#L38).

### D-03. SES inline retries are outside the shared sending budget

**P1.** The pinned SES transport acquires shared tokens before each initial raw-send micro-batch. Its inline retry loop resubmits failed commands without acquiring tokens again. During transient failures, retry attempts can overlap with budgeted sends in the same instance and exceed the configured attempt rate. d50 checks the DSN and searches the source for `flock(`, which does not verify retry accounting. This is separate from the documented cross-instance quota limitation.

**Acceptance criterion.** Validate the rate with a mocked SES client under transient failures and concurrent sends. Count initial sends and retries against the same budget when approving a plugin revision.

**Disposition: accepted risk.** The current pin remains in use with the documented retry-budget limitation.

Evidence: [initial send and retry paths at the pinned revision](https://github.com/pm-pmaas/etailors_amazon_ses/blob/e9d96d68a48846257fd674afeafdb8bc9aac649f/Mailer/Transport/AmazonSesTransport.php#L174-L245), [d50 verification](../../lib/group-d.sh#L221).

### D-04. Finalization relies on the Composer audit performed at deployment

**P2.** c40 runs `composer audit --locked --no-dev` only when publishing the artifact. Subsequent c40 verification checks the deployed artifact and manifest. f10 has no fresh Composer audit despite the finalization contract listing dependency audit as a verified postcondition. If activation is deferred, advisories published after deployment are outside that pass.

**Acceptance criterion.** Define and enforce audit freshness at public activation while keeping the mandatory deployment audit.

**Disposition: accepted risk.** The owner retained the mandatory Composer audit in c40 and accepted the interval between that audit and public activation without a second check.

Evidence: [c40 verification and apply](../../lib/group-c.sh#L257), [f10 checks](../../lib/group-f.sh#L15), [module contracts](../MODULES.md#module-contracts), [Composer audit](https://getcomposer.org/doc/03-cli.md#audit).

### D-05. d40 accepts incomplete SNS topic ARNs

**P2.** The payload builder checks only the `arn:aws:sns:` prefix and maximum length. An offline probe confirmed it accepts a synthetic ARN without the required region, account and topic fields. d40 then verifies that same value in the local configuration. Provisioning can report SNS configured even though the allowlist entry identifies no AWS topic.

**Acceptance criterion.** Reject malformed topic ARNs locally before writing the allowlist. Keep subscription and feedback delivery checks in the live acceptance test.

**Disposition: accepted risk.** The owner chose optional SNS provisioning with input passed through to Mautic without AWS-format validation.

Evidence: [SNS payload builder](../../lib/group-d-payload.py#L22), [d40 verification](../../lib/group-d.sh#L211), [AWS SNS topic ARN format](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference-arns.html#arn-format).

**Verification limits.** Bash syntax, the existing isolated plugin CLI recovery suite and eight Python registry/payload tests passed. Two PHP bridge tests were skipped because PHP CLI was unavailable. Offline probes confirmed D-01, D-02 and D-05 at the named checks. D-03 and D-04 are source findings. The pinned queue documentation agrees with the installer's `var/queue` paths. Full release boot, real Composer/PHP compatibility, worker processing, AWS sends and SNS callbacks remain unverified. ShellCheck and Bats were unavailable. [Pinned queue layout](https://github.com/wieslawgolec/plugin-filesystem-queue/blob/5e9019d070dcc7f78568547a8b19b337b7ebe2f2/README.md#L75-L85).

## 7. Group E – PHP updates, maintenance, monitoring and recovery

**Result:** two P1 findings and three P2 findings. The review used the local checkout at `9cd14dc5e03f20ebcc612cdf5f473e540c7bfa86`. Group A already records backup coordination with scheduled jobs and PHP updates (A-03 and A-04).

### E-01. The effective unattended-upgrade policy still includes Debian main

**P1.** At the time of the audit, the installer added a security origin in `52mautic-installer-unattended`. APT appends list entries across configuration fragments, so Debian's earlier `50unattended-upgrades` still allowed the main release origin. The installer verified its own fragment and the PHP monitor timer. The dry run checked the exit code with output suppressed. A host could therefore pass verification while Debian main remained eligible for unattended installation. The standard Debian list alone did not establish that Sury was eligible.

**Acceptance criterion.** Verify the effective origins against the approved security-only policy and verify that managed PHP packages stay outside unattended updates.

Evidence: [APT configuration syntax](https://manpages.debian.org/trixie/apt/apt.conf.5.en.html#SYNTAX), [Debian defaults](https://sources.debian.org/src/unattended-upgrades/2.12/data/50unattended-upgrades.Debian#L217).

### E-02. The approved simulation and live APT transaction can diverge

**P1.** The installer lock covers the simulator and apply, but Debian's periodic APT jobs and other package managers use their own locks. APT simulation runs without locking package state. A separate package operation can change the state between simulation and installation. The live command pins the approved PHP versions and forbids removals, but APT still resolves dependencies. Post-update verification checks approved package versions and does not compare the full executed transaction with the approved simulation.

**Acceptance criterion.** Verify that the executing transaction matches the approved action set, and abort before package changes when package state or the plan has changed. Exercise concurrent APT activity on Debian 13.

Evidence: [installer lock](../../php-update.sh#L19), [simulation, validation and apply](../../php-update.sh#L179), [simulation policy](../../lib/php-update-policy.sh#L2), [Debian apt-get simulation and install semantics](https://manpages.debian.org/trixie/apt/apt-get.8.en.html).

### E-03. Health monitoring misses stale or repeatedly failed backups

**P2.** The periodic health probe checks service and scheduled Mautic job status, without checking backup completion or freshness. e30 and e50 verify installed units and active timers. f20 checks the newest catalogued backup for integrity, without an age limit. An isolated probe with integrity checks stubbed accepted an old backup timestamp. Repeated backup failures can therefore coexist with successful periodic health checks and a passing f20 backup check against an older valid set.

**Acceptance criterion.** Surface missed backup completions and expired recovery points according to the agreed backup schedule. Check both timer operation and completed backup age.

Evidence: [periodic health probe](../../lib/group-e-health.sh#L1), [backup unit verification](../../lib/group-e.sh#L278), [f20 backup selection](../../lib/group-f.sh#L36).

### E-04. PHP update verification omits extension checks in FPM

**P2.** Update verification checks required extensions through PHP CLI. For FPM it checks configuration syntax, restarts the changed service and probes the local login page. Those checks do not establish that FPM loads the same required extensions, such as IMAP. The base provisioning code already checks the CLI and FPM separately. An update can be recorded as verified while a feature using an FPM-only missing extension remains broken.

**Acceptance criterion.** Verify required extensions for both SAPIs after an update. Cover drift that affects FPM while CLI stays healthy.

Evidence: [update verification](../../php-update.sh#L57), [base PHP verification](../../lib/group-b.sh#L347), [IMAP verification](../../lib/group-b.sh#L401).

### E-05. An interrupted approval has no built-in retry when no packages changed

**P2.** The approval state is persisted before APT runs. If execution stops at that point, the status remains `approved` even though the original package versions are still installed. A fixture of that state caused `--verify` to fail on version mismatch and both `--approve` and `--monitor` to reject further work. The documented recovery requires the operator to get the approved versions installed manually before verification can clear the pending state.

**Acceptance criterion.** Provide a documented, guarded reconciliation path for a demonstrably untouched transaction. Keep partially applied or ambiguous transactions subject to manual recovery.

Evidence: [pending approval handling](../../php-update.sh#L100), [approval before APT](../../php-update.sh#L185), [PHP update recovery](../PHP-UPDATES.md#review-and-approve).

**Verification limits.** Bash syntax, all 12 generated unit/timer contract checks and the isolated queue coordination suite passed. Isolated Bash probes confirmed the selection and pending-state behavior in E-03 and E-05. E-01, E-02 and E-04 are source findings. ShellCheck, Bats and Linux `flock` were unavailable locally. Live APT, systemd, PHP-FPM and reboot recovery on Debian 13 remain unverified.

## 8. Group F – Finalization, documentation, test coverage and regressions

**Result:** one P1 finding and three P2 findings. The review used the local checkout at `9cd14dc5e03f20ebcc612cdf5f473e540c7bfa86`. Four isolated Bash probes confirmed the state transitions below. Earlier groups cover CI dependencies (A-05), SMTP process identity (C-04), Composer audit freshness (D-04) and backup freshness (E-03).

### F-01. Failed finalization can leave the public gate open

**P1.** f40 publishes `live` before its last verification and provides no rollback if that verification fails. The dispatcher writes `f40.verified` later. The Nginx gate uses `live` for production TLS and does not consult the dispatcher marker. With the other gate conditions satisfied, a failed run can leave the instance public. A fixture returned 20 from f40 apply after an injected verification failure and left the new `live` file in place.

**Acceptance criterion.** A failed first activation leaves the gate closed or has a safe, explicit recovery state. Cover failures after publication and before dispatcher completion. Preserve the recorded SMTP outcome and an already active instance.

Evidence: [f40 publication order](../../lib/group-f.sh#L213), [dispatcher verification and marker write](../../lib/module.sh#L60), [Nginx activation gate](../../lib/group-c.sh#L302).

### F-02. S/MIME certificate expiry or renewal invalidates completed finalization

**P2.** f40 reapplies the current sender and recipient certificate policy before reading the historical SMTP receipt. A certificate with less than seven days remaining fails policy. A renewed certificate for the same recipient changes the fingerprint expected in both historical records. Either event can block `--resume` after an already accepted email, even when no new send is required. The fixture reproduced policy rejection and fingerprint mismatch against a previously accepted receipt.

**Acceptance criterion.** Verify historical acceptance against the recorded intent. Apply the current certificate and sender policy before new sends, and keep ambiguous sends blocked.

Evidence: [mail policy and receipt verification](../../lib/group-f.sh#L108), [recorded-state resume checks](../../install.sh#L193), [credential delivery documentation](../FINALIZATION.md#encrypted-credential-email).

### F-03. Resume stops before f30 can remove a recoverable orphan

**P2.** An interrupted atomic write after f30 has been recorded can leave a root-owned mode-0600 `.tmp.*` file. f30 classifies this as cleanable and returns 10. The early resume pass sees the recorded f30 marker and stops before the cleanup phase. The fixture confirmed that a valid orphan changed f30 verification from 0 to 10 and that targeted cleanup restored 0.

**Acceptance criterion.** Document and test the targeted f30 recovery with an otherwise healthy instance. Keep unexpected files and permissions as hard failures.

Evidence: [atomic staging](../../lib/common.sh#L50), [f30 cleanup](../../lib/group-f.sh#L78), [early resume checks](../../install.sh#L193).

### F-04. An interrupted disabled-email decision requires SMTP reconciliation

**P2.** With `SEND_PASSWORD_EMAIL=no`, f40 still writes separate intent and receipt records. If stopped between those writes, verification classifies the missing receipt as ambiguous delivery and refuses apply. The test fixture reached this state with sending disabled. The reconciliation guide assumes there was a mail attempt and gives no path for an interrupted disabled-email decision.

**Acceptance criterion.** Recover a matching disabled-email intent without invoking SMTP. Preserve manual reconciliation for enabled-email intents with no receipt.

Evidence: [email status and apply](../../lib/group-f.sh#L133), [disabled-email branch](../../lib/group-f.sh#L169), [manual reconciliation](../FINALIZATION.md#manual-reconciliation-after-an-ambiguous-send).

**Verification limits.** The Group F Bash syntax and static contract checks and the four mocked SMTP Python tests passed. The existing f40 Bats suite covers no-resend semantics for enabled email. It has no test for the activation transition, certificate lifecycle, or disabled-email interruption. ShellCheck and Bats were unavailable. Real Nginx/TLS activation, SMTP delivery and a complete Debian 13 run remain unverified.

## 9. Registrul constatărilor

| ID | Constatare | Prioritate |
|---|---|---|
| A-01 | Importuri lipsă în restore | P0 |
| A-02 | Configurația SES/SNS a sursei păstrată implicit | P1 |
| A-03 | Conflict între backup și joburile serializate | P1 |
| A-04 | Coordonare incompletă între lock-uri | P1 |
| A-05 | CI incomplet din cauza dependențelor lipsă | P1 |
| B-01 | A missing c80 marker blocks c80 recovery after activation | P1 |
| B-02 | c70 completion-write failure blocks resume after initialization | P1 |
| B-03 | Plugin registry review blocks unrelated targeted repairs | P2 |
| B-04 | Shared prerequisites are reverified across stages | P2 |
| C-01 | Duplicate hostnames can disrupt an existing instance | P1 |
| C-02 | Pre-activation web access trusts all loopback clients | P2 |
| C-03 | Maintenance lock is accessible across instance accounts | P1 |
| C-04 | SMTP sender shares the application runtime identity | P2 |
| D-01 | Plugin dependencies are outside the deployment compatibility check | P1 |
| D-02 | Interrupted publication can skip cache refresh on resume | P1 |
| D-03 | SES inline retries are outside the shared sending budget | P1 |
| D-04 | Finalization relies on the Composer audit performed at deployment | P2 |
| D-05 | d40 accepts incomplete SNS topic ARNs | P2 |
| E-01 | Effective unattended-upgrade policy includes Debian main | P1 |
| E-02 | The approved simulation and live APT transaction can diverge | P1 |
| E-03 | Health monitoring misses stale or repeatedly failed backups | P2 |
| E-04 | PHP update verification omits FPM extension checks | P2 |
| E-05 | Interrupted approvals without package changes have no built-in retry | P2 |
| F-01 | Failed finalization can leave the public gate open | P1 |
| F-02 | S/MIME certificate lifecycle invalidates completed finalization | P2 |
| F-03 | Resume stops before f30 can remove a recoverable orphan | P2 |
| F-04 | Interrupted disabled-email decision requires SMTP reconciliation | P2 |

## 10. Evaluare și continuare

Separarea bibliotecilor, checksum-urile, staging-ul pentru restore, importul SQL preliminar într-o bază temporară și mecanismele de blocare sunt abordări adecvate. Problemele identificate sunt predominant de interacțiune între componente. Nu rezultă momentan necesitatea unei restructurări fundamentale.

Se recomandă finalizarea tuturor grupelor înainte de implementarea corecțiilor, pentru identificarea cauzelor arhitecturale comune.

**Group A verification limits.** The Group A review used GitHub source and CI logs. Full test and Debian 13 results were unavailable. The earlier isolated PHP test has no recorded execution evidence here, so A-02 remains supported by code inspection.

**C2 review complete.** Groups A through F record 27 findings (one P0, 14 P1 and 12 P2). These are review priorities. Corrections, a complete Linux CI run and Debian 13 acceptance remain release gates. Review and prioritize corrections on the evidence above before changing installer behavior.
