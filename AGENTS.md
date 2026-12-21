# Agent instructions
- Communicate with the owner in Romanian; code, comments and repository docs in English.
- Read this file and docs/ROADMAP.md first. Read only the relevant section of ARCHITECTURE.md or MODULES.md. Inspect targeted files and Git diffs; avoid whole-repository dumps.
- docs/ROADMAP.md is the authoritative implementation and audit status. Keep historical milestones in CHANGELOG.md and link to the roadmap from other docs.
- Preserve approved decisions. Summarize intended changes and obtain owner approval before changing scope or implementing a new design. Do not repeat settled questions.
- Prefer small reviewable commits and concise reports: changed files, tests, blockers, next action. Update ROADMAP.md only when state changes; CHANGELOG.md for user-visible changes.
- Never commit secrets, disable Composer security checks, report unexecuted tests as passed, or deploy an unverified artifact to production.
- Use Bash, ShellCheck and Bats. Check actual preconditions and postconditions; mandatory failures stop execution. Do not use global chmod/chown on application trees.
- Treat legacy installers as references, not trusted executable inputs. Keep application security backports in IonutOjicaDE/mautic, not this repository.
