# AGENTS.md
**Single source of truth for coding agents** (Claude Code, Cursor, Copilot, Aider, etc.) working in this repo.  
Takes precedence over `README.md`, `CONTRIBUTING.md`, `Resources/projectPlan.md`, and similar instruction files when workflow rules conflict.  
Claude Code users: symlink with `ln -s AGENTS.md CLAUDE.md` or reference via `@AGENTS.md` from a minimal `CLAUDE.md`.

## Orchestration Contract
This file codifies repo rules, boundaries, workflows, and repeatable skills. If same correction repeats, formalize it here instead of re-prompting it.

## Project Overview
DDM OS Reminder is macOS-only, MDM-agnostic reminder system for DDM-enforced macOS update deadlines.

- Primary runtime flow lives in `reminderDialog.zsh`, deployed as `/Library/Management/<rdnn>/dor.zsh` through `launchDaemonManagement.zsh`, and packaged by `assemble.zsh`.
- v4 scheduling uses a heartbeat `LaunchDaemon` which calls `dor-starter.zsh`; the starter consults `/Library/Management/<rdnn>/dor-state.plist` before deciding whether to launch `dor.zsh`.
- `assemble.zsh` embeds `reminderDialog.zsh` into `launchDaemonManagement.zsh` via heredoc. Reminder logic changes are not deployment-ready until re-assembled.
- Runtime reads `/var/log/install.log`, resolves trustworthy DDM enforcement state, then uses swiftDialog to present user-facing reminder messaging.
- Optional emergency fallback lives at `/Library/Management/<rdnn>/dor-fallback-declaration.plist`; runtime may select it after normal DDM resolution returns `missing`, `conflict`, `noMatch`, or `invalidVersion`.
- Baseline reminder slots are admin-controlled through `DailyReminderTimes` in deployed preferences. Mutable scheduler state does not belong in managed/local preference payloads.
- Past-deadline aggressive mode is default-on through `AggressiveModePastDeadlineHours` / `AggressiveModeFrequencyMinutes`; support suppression is runtime-only via `/Library/Management/<rdnn>/dor-aggressive-kill`.
- Project does not perform OS updates, target non-macOS platforms, or act as general-purpose update/remediation framework.

## Key Commands
- Validate syntax after every Zsh edit: `zsh -n reminderDialog.zsh`, `zsh -n launchDaemonManagement.zsh`, `zsh -n assemble.zsh`, `zsh -n Resources/reminderDialogPreferenceTest.zsh`, and `zsh -n Resources/diagnoseReminderState.zsh` when touched
- Fastest runtime smoke test: `zsh reminderDialog.zsh demo`
- Build deployable artifacts: `zsh assemble.zsh`
- Review build and packaging workflow: `zsh assemble.zsh --help`
- Preference/dialog validation helper: `zsh Resources/reminderDialogPreferenceTest.zsh --help`
- Client-state diagnosis (uploaded logs/plist): `zsh Resources/diagnoseReminderState.zsh --help`
- Pre-release test suite (root, test Mac, full checkout: ZIP or clone): `sudo zsh Tests/runTests.zsh` (unit), `sudo zsh Tests/runTests.zsh --integration` (deploys `com.example.dortest` in `Script` mode only); see `Tests/README.md`

## Agent Workflow
- Confirm this file is loaded before starting non-trivial work.
- Default user-facing communication mode: `$caveman full`, except for security warnings, irreversible actions, or clear user confusion.
- Ground decisions in repo truth first: inspect script behavior, nearby docs, and helpers before changing policy or behavior.
- Use surgical edits. Reference exact functions, sections, preference keys, or paths instead of pasting broad rewrites.
- Treat context like scalpel, not net. Gather only enough local evidence to make smallest correct change.
- After any edit to `reminderDialog.zsh`, `launchDaemonManagement.zsh`, or `assemble.zsh`, run `zsh -n` on modified scripts immediately.
- After reminder runtime behavior changes, use `zsh reminderDialog.zsh demo` as first feedback loop.
- When reminder logic affects deployment behavior, re-assemble before treating change as deployment-ready.
- Never introduce debug, fixture, or local-test behavior into default production paths unless task explicitly requires it.
- Prefer batching related work into one well-scoped prompt; if repeated task pattern emerges, capture it in Skills below.

## Skills
Invoke relevant skill name during planning.

### Pre-release Review Skill
Use [`pre-release-review`](Resources/skills/pre-release-review/SKILL.md) for an independent, read-only release-readiness audit. Supply the target version; branches default to `development` and `main`. Keep the detailed review workflow in that canonical skill.

### Reminder Runtime Change Skill
1. Start from nearest owning function or decision path in `reminderDialog.zsh`.
2. Preserve DDM trust rules, suppression semantics, and structured logging.
3. Preserve scheduler contract: baseline runs resolve from `DailyReminderTimes`; exact-time reschedules live in `dor-state.plist`; manual/demo runs do not mutate daemon scheduler state.
4. Run `zsh -n reminderDialog.zsh` immediately after edit.
5. Run `zsh reminderDialog.zsh demo` as first behavior check.
6. If deployment behavior changed, re-assemble and review affected docs.

### Deployment Flow Change Skill
1. Trace change across `launchDaemonManagement.zsh`, `assemble.zsh`, generated plist/mobileconfig expectations, `dor-starter.zsh`/`dor-state.plist`/`dor.pid` runtime assets, and RDNN-sensitive paths.
2. Preserve embedded-script contract: `reminderDialog.zsh` changes are not live in deployment flow until assembled.
3. Run `zsh -n` on every touched Zsh script immediately after edit.
4. Review `Resources/README.md` and packaging helpers before calling work complete.
5. Do not regenerate tracked `Artifacts/` unless task explicitly requires it.

### Preference or Localization Change Skill
1. Start from `Resources/sample.plist` and nearby runtime preference reads.
2. Preserve precedence `Managed Preferences -> Local Preferences -> Defaults`.
3. Keep `PlistBuddy`-based reads and existing key-mapping behavior.
4. Validate fallback behavior, especially English and existing language families.
5. Update docs and changelog when operator-facing behavior changes.

### Diagnose Client State Skill
1. Required uploads are the client-side log, `/var/log/install.log`, and the client-side `.plist`.
2. Run `zsh Resources/diagnoseReminderState.zsh` when available; follow `Resources/skills/diagnose-client-state/SKILL.md`.
3. The client log's `DDM update check:` line (`Normal DDM resolver result` before `5.2.0`) is what that Mac did. Do not re-decide resolver status.
4. Read-only: do not write preferences, scheduler state, or LaunchDaemons.

### Security Workflow Change Skill
1. Treat `.github/workflows/security-scan.yml` as a blocking security gate: Semgrep runs with `--error`, Gitleaks is blocking, and finalizer steps should fail when findings or upload failures require attention.
2. Pin every GitHub Actions `uses:` reference in `security-scan.yml` to a full 40-character commit SHA, not a mutable tag or branch. Keep the upstream tag as a trailing maintenance comment, for example `uses: actions/checkout@<40-char-sha> # v6`.
3. When refreshing action pins, resolve annotated tags to the underlying commit SHA before updating the workflow.
4. Do not weaken blocking scan behavior, SARIF upload conditions, or finalizer failure logic unless the task explicitly asks for a policy change.
5. Validate workflow edits with `git diff --check` and confirm no mutable action refs remain in `security-scan.yml`.

## Boundaries
**Always allowed without asking**
- Read any repository file.
- Run non-mutating searches, diffs, syntax checks, and demo-mode validation.
- Make small targeted edits that preserve established Zsh style and repo contracts.
- Update docs that must stay aligned with behavior changed in current task.

**Ask before doing**
- Add new production dependencies or external runtime checks.
- Regenerate or replace tracked files under `Artifacts/`.
- Change preference names, default values, precedence, or deployed plist/mobileconfig contracts.
- Change LaunchDaemon label/path conventions, RDNN placeholder strategy, or script/log path contracts.
- Change default reminder timing, post-deadline restart behavior, or user-facing suppression semantics.
- Prepare release-facing updates whose main purpose is packaging, artifact refresh, or release publication.

**Never do**
- Break RDNN consistency across `reminderDialog.zsh`, `launchDaemonManagement.zsh`, generated plist, and generated mobileconfig.
- Replace `PlistBuddy`-based preference reads with `defaults read`.
- Add non-macOS behavior or vendor-lock core reminder flow to one MDM.
- Overwrite unrelated local changes or edit outside task scope without explicit approval.

## Source of Truth
When files disagree, prefer:

1. `reminderDialog.zsh`, `launchDaemonManagement.zsh`, and `assemble.zsh` for implemented behavior, deployment flow, and `scriptVersion`.
2. `Resources/sample.plist` for canonical deployable preference surface and shipped default values.
3. `README.md`, `Resources/README.md`, and `Diagrams/` for current operator and deployment documentation.
4. `CHANGELOG.md` for shipped behavior history and release notes.
5. `Resources/projectPlan.md` for historical architecture and product context, not runtime truth.

## Mission and Scope
Mission: give Mac admins prominent, actionable, customizable user messaging for DDM-enforced macOS update deadlines while staying MDM-agnostic, deployment-friendly, and operationally observable.

In scope:
- DDM-enforced macOS update deadline detection and reminder messaging
- swiftDialog UX and supporting deployment workflow
- LaunchDaemon-managed scheduling, preference-driven customization, and structured logging
- Packaging helpers, configuration generation, localization support, and admin validation tooling

Out of scope:
- non-macOS support
- performing OS updates as primary behavior
- general software-update prompting beyond DDM-enforced macOS deadlines
- replacing MDM platforms, softwareupdate orchestration, or full compliance suites

## Implementation Priorities
1. Preserve trustworthy DDM deadline and target-version resolution from `/var/log/install.log` and related declaration state.
2. Preserve RDNN consistency end-to-end. Silent RDNN mismatch is highest-risk configuration bug.
3. Keep preference behavior stable: `Managed Preferences -> Local Preferences -> Defaults`.
4. Keep reminder semantics stable: quiet period begins after user interaction, not dialog display; past-due enforcement state may wait up to 5 minutes for refreshed DDM state before acting; aggressive mode starts after `AggressiveModePastDeadlineHours` unless the support kill switch exists; once aggressive mode is active, `Open Software Update` and dismissal paths keep exact-time redisplay scheduling until compliance or support suppression.
5. Keep user-facing reminder behavior clear, actionable, and observable through structured logging.
6. Keep assembled deployment workflow predictable across heartbeat daemon, starter/state assets, script, plist, mobileconfig, and self-extracting helper paths.

## Key Files
- `reminderDialog.zsh`: core runtime logic, deadline parsing, user checks, dialog rendering, logging
- `launchDaemonManagement.zsh`: deployment and reset logic, heartbeat LaunchDaemon creation/loading, embedded `dor.zsh` and generated `dor-starter.zsh` writer, runtime asset cleanup, MDM Script Parameter 4 reset handling, and Parameters 5/6 fallback persistence
- `assemble.zsh`: artifact builder, RDNN harmonization, heredoc embedding, syntax checks, plist and mobileconfig generation
- `README.md`: current project overview, features, upgrade notes, operator guidance
- `Resources/README.md`: assembly, packaging, plist/mobileconfig, EA, preference-test, and client-state diagnosis instructions
- `Resources/sample.plist`: canonical localization and preference surface for generated configs
- `Resources/reminderDialogPreferenceTest.zsh`: preference-driven dialog validation helper
- `Resources/diagnoseReminderState.zsh`: read-only, redacted fact sheet from uploaded client log, `install.log`, and plist, or from live paths on the affected Mac via `--rdnn`; opt-in `--no-redaction` with `--rdnn` also saves the unredacted fact sheet to `/Library/Management/<rdnn>/`
- `Resources/skills/diagnose-client-state/SKILL.md`: agent instructions for client-state diagnosis
- `Tests/runTests.zsh`, `Tests/lib/testHelpers.zsh`, `Tests/unit/`, `Tests/integration/`: pre-release test suite; tests extracted copies of the scripts in its own checkout and never edits production scripts or `Artifacts/`
- `CHANGELOG.md`: release history and shipped behavior summary
- `Artifacts/`: generated build outputs that may be tracked; do not refresh casually

## Current Runtime Hotspots
- Deadline resolution must fail safely when declaration state is missing, conflicting, invalid, or stale. Recognized unresolved states suppress reminder dialog unless a validated DDM Emergency Fallback is selected.
- DDM Emergency Fallback is eligible for resolver statuses `missing`, `conflict`, `noMatch`, and `invalidVersion`; confirmed DDM always wins, absent or invalid fallback preserves suppression, and unknown states fail closed. Exception: a `conflict` from a leftover declaration (`Declaration persisted after 'No updates found for DDM to enforce'`) or a different offered update (`Available descriptor <version> disagrees with DDM declaration <version>`) that the installed macOS already meets skips fallback and logs at `[NOTICE]`, not `[WARNING]`.
- Fallback configuration stays in `dor-fallback-declaration.plist`, never managed/local preferences or `dor-state.plist`. Past fallback deadlines use their supplied timestamp and never wait for `setPastDuePaddedEnforcementDate`. Parameter 6 is stored verbatim; a zone-less deadline is device-local (resolved per run, like Apple's `EnforcedInstallDate`), `Z` is UTC. Deployment warns (still writes) on a past deadline; when DDM is `resolved`, runtime warns on an invalid fallback plist or a stale one (any version mismatch or different deadline epoch) without changing the outcome. Zone-less timestamps in `epochFromISO8601Timestamp` are civil/clock range-checked, so impossible declaration dates fail to parse.
- Post-deadline restart workflow gates on effective post-deadline epoch when safely resolved, not raw `EnforcedInstallDate` alone.
- Quiet period starts after user interaction, not when dialog first appears.
- Outside-display-window initial/periodic check ignores the most recent interaction only when it is strictly earlier than `LastDeclarationChangeDetected` (logs `[NOTICE] Ignoring reminder interaction from …`); quiet-period suppression still uses that interaction. An unparseable or future change time logs `[WARNING]` and applies no cutoff.
- Baseline reminder slots resolve from `DailyReminderTimes` in deployed preferences. Default sample values (`08:00,12:00,16:00`) are fallback defaults, not runtime hardcodes.
- Pre-deadline minute thresholds resolve from `MinutesBeforeDeadlineReminderSchedule` (`45,30,15,10,5` by default). Per-threshold delivery state stays in `dor-state.plist`.
- Past-deadline aggressive cadence resolves from `AggressiveModePastDeadlineHours` (`2` by default) and `AggressiveModeFrequencyMinutes` (`20` by default). Mac Admins can effectively suppress it with a high hour value such as `720`; support can temporarily suppress it with `/Library/Management/<rdnn>/dor-aggressive-kill`.
- Low-battery warning (`MinimumBatteryPercentage`, `0`–`100`, default `50`; `0` disables) is messaging-only: warn only on positive `pmset -g ps` evidence (`Battery Power` + parsed `-InternalBattery-` charge below threshold), never on AC/UPS/no-battery/unreadable states, never gate `Prompt`/`Force`, keep `{batteryWarningMessage}` in restart mode, and never simulate power state in production (preview via `reminderDialogPreferenceTest.zsh --battery-percentage`).
- Update Tonight suppression is runtime-only (no preference key). Same-day, post-boot `SUOSUInstallTonightManager: Queued` + `SUOSUScheduler: ARMED (… simulated=NO)` evidence for the target version suppresses normal reminders until local midnight. Threshold, aggressive, and Force bypass it, and it never applies when the effective deadline is at or before midnight. `UpdateTonightSuppressionUntil` lives only in `dor-state.plist`.
- `dor-starter.zsh` is expected to exit quietly when `NextScheduledReminder` is `FALSE` or future-dated. Exception: once per boot, after `scutil` (`State:/Users/ConsoleUser`) reports the same console user on two heartbeats, the starter launches `DOR_LAUNCH_REASON=postBoot` (marker `LastBootReevaluation` = `kern.boottime` epoch); the first heartbeat only writes runtime-only `PostBootConsoleUserSeen` = `<bootEpoch>:<user>` (after the DarkWake check), logs `[NOTICE]`, and exits. Due/scheduled launches get no extra heartbeat. Second exception: with a future schedule, a console user, and no post-boot run pending, the starter launches `DOR_LAUNCH_REASON=declarationChange` when the active `Declarations` in `/var/db/softwareupdate/SoftwareUpdateDDMStatePersistence.plist` (`TargetOSVersion|<TargetLocalDateTime digits>`, sorted, `md5`; zero declarations is a valid fingerprint) differ from runtime-only `LastDeclarationFingerprint`. Every launch records the fingerprint after the DarkWake check; an unreadable or unrecognized plist leaves it untouched; a missing stored value only seeds; a failed write blocks only a `declarationChange` launch. On every launch path, a non-empty stored fingerprint that differs first writes runtime-only `LastDeclarationChangeDetected` (`YYYY-MM-DD:HH:MM:SS`); if that write fails, the fingerprint stays unchanged so the next heartbeat retries (`declarationChange` launch: `[ERROR]`, no launch; others: `[WARNING]`, launch anyway). `FALSE` and a live `dor.pid` skip the check. Both re-evaluation runs share the reschedule-only gate with their own log label (`Post-boot` / `Declaration-change`). While an update is still required, that run only moves the schedule earlier unless a threshold, aggressive, or Force reminder is due; compliant or suppressed runs take their normal outcome (for example, the next baseline slot). During a Maintenance DarkWake (`pmset -g systemstate` lists `CPU` but not `Graphics`), a due starter logs `[NOTICE] DarkWake detected …` and exits without launching or writing state; unrecognized `pmset` output fails open. Check `dor-state.plist` before treating a no-op heartbeat as failure.
- No reminder mode bypasses the runtime DarkWake check before dialog build: a DarkWake run schedules an exact retry 60 seconds later (starter runs only) and logs `No reminder shown: the Mac is in a Maintenance DarkWake …`, so threshold, aggressive, and Force reminders never slip to a later baseline slot. The Force loop in `displayReminderDialog` re-checks before each redisplay and before a timer (`4`) restart via `deferForceRestartForDarkWake` (60-second retry, no restart); a `0` click still restarts.
- Only starter-launched runs should mutate `dor-state.plist` or `dor.pid`; direct/manual/demo runs bypass daemon scheduler writes.
- `dor.pid` counts as active (starter and runtime `initializeDorPidFile`) only when its mtime is at or after `kern.boottime` and `ps -p <pid> -o command=` contains the deployed `dor.zsh` path; otherwise log `[WARNING] Removing stale PID file '…' (<reason>).` and remove it. State reads (`readStateValue`, `readReminderStateKey`) keep PlistBuddy output only on exit `0`. State writes (`writeStateValue`, `writeReminderStateKey`) read the key back and fail on a mismatch, because PlistBuddy exits `0` when it cannot save the plist. While `dor-state.plist` cannot be written, the starter never launches `dor.zsh` and logs `[ERROR] Unable to update scheduler trigger state; not launching main script.` on every heartbeat.
- Once aggressive mode is active, `Open Software Update` and dismissal paths should keep exact-time redisplay scheduling; non-aggressive update flows still return to the next baseline reminder slot unless a configured pre-deadline minute threshold or the aggressive-mode start (effective deadline + `AggressiveModePastDeadlineHours`, kill switch absent) is earlier.
- `displayReminderDialog` re-runs `evaluateAggressiveModeState` when the dialog returns, before the threshold auto-refresh dispatch, so a reminder (threshold or not) answered after the aggressive-mode start schedules `AggressiveModeFrequencyMinutes` from the answer. A threshold dialog ending without a user-interaction return code stays undelivered and retries in 60 seconds only when that retry is before the effective deadline; return code `9` never retries.
- When `/var/db/softwareupdate/SoftwareUpdateDDMStatePersistence.plist` is readable, `install.log` declaration candidates must match one of its active `Declarations` (`TargetOSVersion` + `TargetLocalDateTime`); runtime and both Pending-OS EAs share this rule. Ignored (uncorroborated) candidates log `[NOTICE]` only when the installed macOS is valid and `is-at-least` every ignored target version; otherwise `[WARNING]`. Missing or unrecognized plist keeps `install.log`-only behavior with runtime `[WARNING]` (accepted residual risk documented in `SECURITY.md`). Update Tonight positive evidence must come from `softwareupdated[pid]`.
- `assemble.zsh` splices `ScriptLog` into generated Zsh; imported values must pass `isSafeScriptLogPath` (plain absolute path, `<rdnn>.log` basename) and the assembled script is re-checked with `zsh -n` after the final `scriptLog` rewrite.
- Preference reads use one PlistBuddy call per key via `readPreferencePlistValue` (`0` found, `1` key absent, `2` plist missing/unreadable); never store output from a failed read. `loadPreferenceOverrides` fingerprints managed/local plists around the load; on a change or unreadable read it logs `[WARNING]`, waits up to 10 seconds for a stable plist, resets state, and reloads once.
- Console-user resolution rejects `loginwindow`, `_mbsetupuser`, and `root` before building per-user dialog context.
- Root runtime temp files (icons, swiftDialog `--commandfile`, threshold marker) live only in per-run `mktemp -d` `/var/tmp/<organizationScriptName>.XXXXXX` (root `0755`, files `0644`; swiftDialog 3 reads them as console user). Never write fixed `/var/tmp` names as root.
- Branding icons: one reachability wait (up to 5 seconds), then parallel `curl` with one retry; only image MIME types count as success. Last good downloads cache as root-owned `/Library/Management/<rdnn>/dor-icon-macos-<major|default>.png` and `dor-icon-overlay-<light|dark>.png` (not written in demo mode), copied into the per-run directory before use. Fallback: macOS icon to cache, then `Software Update.app`, then `Finder.app`; overlay to cache, then no `--overlayicon`.
- swiftDialog runs from `/Library/Application Support/Dialog/Dialog.app/Contents/MacOS/dialogcli`; root `PATH` excludes `/usr/local`.
- `All`/`Script` redeploys preserve `dor-aggressive-kill`, `dor-state.plist` (clearing only `NextScheduledReminder`), and `dor-icon-*` cache files; only `Uninstall` removes them. Deployed `dor.zsh`/`dor-starter.zsh` are written to adjacent temp files, `zsh -n` validated, then atomically moved.
- `reminderDialog.zsh` changes are not live inside `launchDaemonManagement.zsh` until `zsh assemble.zsh` runs.

## Repository Rules
- Repo does not use `VERSION.txt`. Release-state truth comes from script `scriptVersion` values plus `README.md` and `CHANGELOG.md`.
- `assemble.zsh` is enforcement point for RDNN alignment and deployable artifact generation.
- Default RDNN placeholder is `org.churchofjesuschrist`. Preserve suffix meanings: `dor` = LaunchDaemon/runtime asset prefix, `dorm` = managed preference domain suffix.
- Admin-controlled baseline schedule lives in `DailyReminderTimes` within managed/local preferences. Mutable scheduler state must stay in `dor-state.plist`, not deployable preference payloads.
- Treat `Artifacts/` as generated but potentially tracked output. Do not rebuild or replace artifacts unless task specifically calls for it.
- Localization additions should usually start in `Resources/sample.plist`; runtime and config generators are designed to carry those keys forward.
- GitHub Actions in `.github/workflows/security-scan.yml` must use full commit-SHA pins for `uses:` actions, with the human tag retained only as a comment (for example `# v6`).
- Submit PR-targeted guidance against `development` branch unless task or maintainer instruction says otherwise.
- `waitForIdleRuntime` in `Tests/lib/testHelpers.zsh` treats any running deployed `dor.zsh` as active, even before it writes `dor.pid`, and returns idle only after three idle checks over 1 second. Do not narrow it to a `dor.pid` check; the starter logs its launch line just before `dor.zsh` starts.
- Check `git status` before editing shared docs, generated artifacts, or cross-cutting files so unrelated local work is not overwritten.
- Avoid hidden behavior changes during refactors.
- If behavior, preferences, or operator workflow change, update affected docs in `README.md`, `Resources/README.md`, `Diagrams/`, and `CHANGELOG.md` as needed.

## Scripting Style
These rules override ad-hoc prompting. Match established shipped-script style unless user explicitly asks otherwise.

1. Keep lowerCamelCase for variables and function names. Exception: existing `PLACEHOLDER_MAP`.
2. Keep function declaration style `function name() {` with same-line braces for control flow.
3. Prefer `"${var}"` expansions and existing quoting patterns.
4. Preserve visual sectioning: hash walls, hash-space clusters, dash sub-sections, and roomy spacing.
5. Keep comments intentional and sparse. Use them for why or what-next, not line-by-line narration.
6. Route logging through existing helper functions and preserve format `<scriptName> (<version>): <timestamp> - [<level>] <message>`.
7. Keep new deadline, suppression, or restart-threshold logic observable with `[NOTICE]` or `[WARNING]` logs.
8. Preserve preference reads through `PlistBuddy` and existing key-mapping logic.
9. Preserve deployed naming and path conventions tied to RDNN:
   - `/Library/LaunchDaemons/{RDNN}.dor.plist`
   - `/Library/Management/{RDNN}/dor.zsh`
   - `/Library/Management/{RDNN}/dor-starter.zsh`
   - `/Library/Management/{RDNN}/dor-state.plist`
   - `/Library/Management/{RDNN}/dor.pid`
   - `/Library/Managed Preferences/{RDNN}.dorm.plist`
   - `/var/log/{RDNN}.log`

## Quality Bar
- DDM resolution must fail safely when declaration state is missing, conflicting, invalid, or stale.
- Reminder suppression rules must stay explicit and logged.
- Demo mode must remain fast, reliable local validation path.
- LaunchDaemon deployment and reset flow must stay predictable and recoverable.
- Generated plist and mobileconfig output must remain aligned with runtime preference surface.
- Localization changes must not break English fallback behavior or existing language families.

## Required Validation
1. Run `zsh -n` on every modified Zsh script, including `Resources/diagnoseReminderState.zsh` when touched.
2. For `reminderDialog.zsh` behavior changes, run `zsh reminderDialog.zsh demo`.
3. For `assemble.zsh` or deployment-flow changes, review generated artifact expectations against `Resources/README.md` and related docs before calling work complete.
4. For packaging changes, account for self-extracting bundle workflow in `Resources/createSelfExtracting.zsh` and validate generated `.mobileconfig` with `/usr/bin/plutil -lint`.
5. For `.github/workflows/security-scan.yml` changes, verify GitHub Actions `uses:` refs are pinned to full commit SHAs and no mutable action tags or branches remain.
6. For `AGENTS.md` or docs-only changes, verify Markdown structure, terminology, links, and repo references.
7. When behavior, preferences, or operator workflows change, update affected docs in `README.md`, `Resources/README.md`, `Diagrams/`, and `CHANGELOG.md` as needed.
8. Do not add new production dependencies without explicit approval.

## Release Checklist
Apply only for release or packaging prep.

For a pre-release review, follow [`Resources/skills/pre-release-review/SKILL.md`](Resources/skills/pre-release-review/SKILL.md). The audit does not authorize packaging or artifact regeneration.

1. Keep `scriptVersion` aligned across shipped scripts when release-affecting changes touch versioned artifacts.
2. Confirm `README.md` and `CHANGELOG.md` match current behavior, defaults, and deployment workflow.
3. Rebuild artifacts only when release or packaging task explicitly requires it.
4. Review RDNN-sensitive paths, plist/mobileconfig output names, and script log path behavior when touching assembly or deployment code.
5. Verify no test-only, demo-only, or local fixture behavior leaked into production reminder flow.
6. Run `sudo zsh Tests/runTests.zsh --integration --release <ver>` as root on a test Mac and keep the results log (`/var/tmp/dor-tests-<serial>-<timestamp>.log`). `--release <x.y.z>` accepts the top CHANGELOG heading `### Version x.y.z` with an optional ` (DD-Mon-YYYY)` date and rejects `(Unreleased)`; use `--prerelease <x.y.zbN>` for a beta.

## Maintenance
This file is versioned with project. When workflow rules, validation requirements, repo boundaries, or source-of-truth guidance change, update `AGENTS.md`. Keep file concise, directive, and focused on agent decision-making.
