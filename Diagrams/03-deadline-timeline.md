# Deadline Timeline Visualization

This timeline shows how DDM OS Reminder's behavior evolves as the update deadline approaches and after it passes, including default-on aggressive mode and the optional post-deadline restart workflow.

```mermaid
gantt
    title DDM OS Reminder Deadline Timeline
    dateFormat YYYY-MM-DD
    axisFormat %b %d

    section User Experience
    Normal Mac Usage            :done, normal, 2026-05-03, 30d
    Standard Dialog             :active, standard, 2026-06-02, 15d
    Blurscreen Dialog           :crit, blur, 2026-06-17, 24d
    Urgent Dialog               :urgent, 2026-07-11, 21d
    Post-Deadline Update Flow   :postupdate, 2026-08-01, 2d
    Aggressive Update Cadence   :crit, postagg, 2026-08-01, 4d
    Restart Prompt Flow         :postprompt, 2026-08-03, 2d
    Forced Restart Flow         :crit, postforce, 2026-08-03, 2d
    Apple Forces Update         :milestone, force, 2026-08-05, 1d

    section Key Milestones
    First Reminder              :milestone, m1, 2026-06-02, 0d
    Blurscreen Activates        :milestone, m2, 2026-06-17, 0d
    Button Disabled/Hidden      :milestone, m3, 2026-07-11, 0d
    DDM Deadline                :milestone, m4, 2026-08-01, 0d
    Aggressive Eligible         :milestone, m4a, 2026-08-01, 0d
    Restart Eligible (if enabled) :milestone, m5, 2026-08-03, 0d
```

**Note**: Dates above are illustrative only. Post-deadline behavior depends on `AggressiveModePastDeadlineHours`, `AggressiveModeFrequencyMinutes`, `PastDeadlineRestartBehavior`, `DaysPastDeadlineRestartWorkflow`, and uptime eligibility.

## Scheduler Coordination

The heartbeat cadence is constant, but reminder timing is client-side and exact. Four timing sources feed `dor-state.plist`; `dor-starter.zsh` launches the full runtime only when `NextScheduledReminder` is due.

```mermaid
flowchart LR
    Baseline["Baseline reminders<br/><code>DailyReminderTimes</code><br/>08:00, 12:00, 16:00 local"]
    Threshold["Deadline thresholds<br/><code>MinutesBeforeDeadlineReminderSchedule</code><br/>45, 30, 15, 10, 5 minutes"]
    Quiet["Interaction quiet period<br/>last interaction +<br/><code>QuietPeriodMinutes</code>"]
    Aggressive["Past-deadline cadence<br/>start after configured hours<br/>repeat every configured minutes"]
    State["dor-state.plist<br/><code>NextScheduledReminder</code><br/><code>DaemonLastTriggered</code><br/>threshold delivery ledgers"]
    Starter["dor-starter.zsh<br/>60-second due check"]
    Runtime["dor.zsh<br/>evaluate and display"]

    Baseline --> State
    Threshold --> State
    Quiet --> State
    Aggressive --> State
    State --> Starter
    Starter -->|Future or FALSE| Noop["Expected quiet exit"]
    Starter -->|Due| Runtime
    Runtime -->|Starter-launched runs only| State

    style Baseline fill:#c8e6c9
    style Threshold fill:#c8e6c9
    style Quiet fill:#c8e6c9
    style Aggressive fill:#c8e6c9
    style State fill:#ffccbc
    style Starter fill:#e1f5ff
    style Noop fill:#cfd8dc
    style Runtime fill:#81c784
```

Scheduler rules:

- Baseline slots remain administrator-controlled preferences.
- Thresholds can preempt a later baseline or quiet-period time and are delivered once per declaration signature.
- Quiet time begins after recorded user interaction, not when the dialog first appears.
- Aggressive mode starts only after the effective deadline plus `AggressiveModePastDeadlineHours`, unless the support kill switch exists. When that start comes before the next baseline or quiet-period time, it becomes the exact `NextScheduledReminder`.
- Mutable schedule values stay in `dor-state.plist`; they are never written into managed or local preferences.

## Timeline Phases

### Phase 1: Outside Display Window
**Timeline**: More than 60 days before deadline (configurable)

**Behavior**:
- ❌ No regular reminders displayed (one initial reminder if the client log has no recorded interaction, or, starting with `5.4.0`, none since `LastDeclarationChangeDetected`, the time the starter saw the active DDM declarations change)
- Mac operates normally
- DDM enforcement date exists but deadline is far away
- ℹ️ A periodic reminder can still appear every `OutsideDisplayWindowPeriodicReminderDays` (default: `28`) days after the last interaction

**Rationale**: Avoid regular reminders when the deadline is distant while retaining the configured long-range periodic check.

**Configuration**: `daysBeforeDeadlineDisplayReminder = 60`

---

### Phase 2: Standard Reminders (Early Warning)
**Timeline**: 60 to 45 days before deadline (configurable range)

**Dialog Appearance**:
```
┌─────────────────────────────────────────────────┐
│  macOS Update Required                       X │
├─────────────────────────────────────────────────┤
│                                                 │
│  Happy Monday, Dan!                             │
│                                                 │
│  Please update to macOS Sequoia 15.2 to        │
│  ensure your Mac remains secure and compliant.  │
│                                                 │
│  [Open Software Update]  [Remind Me Later]     │
│                                                 │
└─────────────────────────────────────────────────┘
```

**Characteristics**:
- ✅ Button 2 enabled ("Remind Me Later")
- ❌ No blurscreen
- ℹ️ Informational tone
- 📅 Shows days remaining
- 🔄 Triggered when heartbeat scheduling resolves a due reminder (default baseline `08:00,12:00,16:00` via `DailyReminderTimes`)
- 🤝 Respects meeting detection

**User Options**:
1. Click "Open Software Update" → Opens System Settings; normal cadence returns to `DailyReminderTimes`, but this still counts as an interaction for later quiet-period suppression
2. Click "Remind Me Later" → Dismissed and re-displayed after `QuietPeriodMinutes`, unless an earlier pre-deadline threshold reminder is due
3. Close dialog → Same as "Remind Me Later"

**Configuration**:
- `daysBeforeDeadlineDisplayReminder = 60`
- `daysBeforeDeadlineBlurscreen = 45`

---

### Phase 3: Blurscreen Warnings (Escalating Urgency)
**Timeline**: 44 to 21 days before deadline (configurable range)

**Dialog Appearance**:
```
╔═════════════════════════════════════════════════╗
║  🔴 macOS Update Required                    X ║
╠═════════════════════════════════════════════════╣
║  ░░░░░░░░░░░░ BLURRED BACKGROUND ░░░░░░░░░░░░  ║
║                                                 ║
║  ⚠️  Only 14 days remaining!                    ║
║                                                 ║
║  Your Mac will automatically restart and        ║
║  update on Sat, 01-Aug-2026 if not updated.    ║
║                                                 ║
║  [Open Software Update]  [Remind Me Later]     ║
║                                                 ║
╚═════════════════════════════════════════════════╝
```

**Characteristics**:
- ✅ Button 2 still enabled
- ✅ **Blurscreen active** (background dimmed)
- ⚠️ Warning tone intensifies
- 🔴 Visual urgency increased
- 📅 Emphasizes days remaining
- 🔄 Triggered when heartbeat scheduling resolves a due reminder (default baseline `08:00,12:00,16:00` via `DailyReminderTimes`)
- 🤝 Respects meeting detection

**Visual Effect**:
- Background desktop blurred/dimmed
- Dialog appears in center with elevated importance
- User must interact with dialog to restore full visibility

**User Options**:
1. Click "Open Software Update" → Opens System Settings
2. Click "Remind Me Later" → Dismissed and re-displayed after `QuietPeriodMinutes`, unless an earlier pre-deadline threshold reminder is due
3. Cannot easily ignore due to blurscreen

**Configuration**:
- `daysBeforeDeadlineBlurscreen = 45`
- `daysBeforeDeadlineHidingButton2 = 21`

---

### Phase 4: Urgent/Critical (Deadline Imminent)
**Timeline**: 21 days or less before deadline (configurable)

**Dialog Appearance**:
```
╔═════════════════════════════════════════════════╗
║  🔴🔴 URGENT: macOS Update Required           X ║
╠═════════════════════════════════════════════════╣
║  ░░░░░░░░░░░░ BLURRED BACKGROUND ░░░░░░░░░░░░  ║
║                                                 ║
║  🚨 CRITICAL: Only 2 days remaining!            ║
║                                                 ║
║  Your Mac WILL automatically restart and        ║
║  update on Sat, 01-Aug-2026, 8:00 AM            ║
║  if you do not update before the deadline.      ║
║                                                 ║
║  [Open Software Update]  [Remind Me Later] ❌  ║
║                          ^^^^^^^^^^^^^^^^^^^^   ║
║                          DISABLED OR HIDDEN     ║
║                                                 ║
╚═════════════════════════════════════════════════╝
```

**Characteristics**:
- ❌ **Button 2 disabled (greyed out) or hidden**
- ✅ Blurscreen remains active
- 🚨 Urgent/critical messaging
- ⏰ Shows specific deadline date/time
- 🔄 Triggered when heartbeat scheduling resolves a due reminder (default baseline `08:00,12:00,16:00` via `DailyReminderTimes`)
- ⚠️ Meeting deferral is ignored when less than 36 hours remain (rounded days remaining of `1` or less)

**Key Change**: User can no longer postpone

**User Options**:
1. Click "Open Software Update" → Opens System Settings (ONLY option)
2. Close dialog → Returns after `QuietPeriodMinutes`, unless an earlier pre-deadline threshold reminder is due (cannot avoid)

**Rationale**:
- Deadline is imminent; postponement no longer appropriate
- User must take action or accept automatic restart

**Configuration**:
- `daysBeforeDeadlineHidingButton2 = 21`
- `DisableButton2InsteadOfHide = YES` (controls disabled vs hidden)

---

### Phase 4b: Final-Minute Threshold Reminders
**Timeline**: Configured minute thresholds before effective enforcement (default: `45,30,15,10,5`)

**Characteristics**:
- Uses `MinutesBeforeDeadlineReminderSchedule`
- Evaluates against the effective enforcement epoch, including a trusted padded enforcement date when available
- Displays each configured threshold once per resolved deadline/version
- Bypasses `QuietPeriodMinutes` so an earlier threshold interaction does not suppress later 30/15/10/5-minute reminders
- `{minutesBeforeDeadline}` shows the minutes actually remaining until the effective deadline (rounded up, never above the crossed threshold), so a late run (padded deadline, heartbeat delay, wake from sleep) does not overstate time left
- Uses the existing heartbeat + `dor-starter` + `NextScheduledReminder` exact scheduler path

**Runtime State**:
- `PreDeadlineThresholdSignature` identifies the threshold-delivery ledger for the resolved declaration using `<VersionString>|<BuildVersionString>|<effective-enforcement-epoch>`
- `PreDeadlineThresholdDelivered` records configured minute thresholds already displayed for that signature, confirmed by a user-interaction return code (`0`, `2`, `3`, `4`, `10`) or an open-dialog refresh
- Any other return code leaves the threshold undelivered. A starter-launched run then schedules an exact `NextScheduledReminder` 60 seconds later when that retry still comes before the effective deadline. Return code `9` (`SIGKILL`) never retries.
- `PreDeadlineThresholdSkipped` records older thresholds crossed before the most-recent due threshold could be displayed
- When the version, build, or effective enforcement epoch changes, runtime replaces the signature and clears the delivered/skipped lists so the new declaration receives its own threshold sequence
- These keys are mutable runtime state in `/Library/Management/<rdnn>/dor-state.plist`; they are not Configuration Profile preferences

Example:

```text
PreDeadlineThresholdSignature = 26.6|(null)|1785880800
```

Here, `26.6` is the target `VersionString`, `(null)` means Apple did not supply a usable `BuildVersionString`, and `1785880800` is the effective enforcement time as a Unix epoch. The signature can be created while the deadline remains days away because each scheduled run compares the next pending threshold with the next baseline reminder. Its presence does not mean a threshold is currently due. See [PreDeadlineThresholdSignature runtime state](06-configuration-reference.md#predeadlinethresholdsignature-runtime-state) for complete behavior and troubleshooting guidance.

**Configuration**:
- `MinutesBeforeDeadlineReminderSchedule = 45,30,15,10,5`
- Set `MinutesBeforeDeadlineReminderSchedule` to an empty string to disable this phase

---

### Phase 5: Post-Deadline Workflow
**Timeline**: After the deadline has passed and update is still required

**Eligibility Gate for Aggressive Mode**:
- The Mac still requires the enforced update/upgrade
- The effective DDM enforcement deadline has passed
- Hours past the effective deadline are `>= AggressiveModePastDeadlineHours` (default: `2`)
- `/Library/Management/<rdnn>/dor-aggressive-kill` does not exist

**Eligibility Gate for Restart Workflow**:
- `PastDeadlineRestartBehavior` is not `Off`
- The Mac still requires the enforced update/upgrade
- Days past deadline are `>= DaysPastDeadlineRestartWorkflow` (default: `2`)
- Current uptime is at least `PastDeadlineRestartMinimumUptimeMinutes`

**Mode Behavior**:
- `Off` (default): Use aggressive update-focused title/message after the aggressive gate passes; otherwise continue normal update-focused reminder flow
- `Prompt`: Switch to restart-only dialog (`Restart Now`) when restart workflow is eligible; if aggressive mode is also active, dismissal uses the aggressive redisplay cadence
- `Force`: Switch to restart-only dialog with `PastDeadlineForceTimerSeconds`; non-restart dismissal re-displays after `PastDeadlineForceRedisplayDelaySeconds` until restart occurs

**Runtime Notes**:
- If restart mode is eligible by days but uptime is below `PastDeadlineRestartMinimumUptimeMinutes`, restart mode is temporarily suppressed and update-focused flow continues
- Aggressive `Open Software Update` / dismissal / close / keyboard quit / timer interactions schedule an exact `NextScheduledReminder` at `now + AggressiveModeFrequencyMinutes * 60` when launched by `dor-starter.zsh`
- Runtime re-checks aggressive mode when the dialog returns. A reminder shown before the aggressive-mode start and answered after it (including a pre-deadline threshold reminder) uses the aggressive cadence from that answer, not the next baseline slot or quiet period, unless the support kill switch exists
- A reboot does not clear a future `NextScheduledReminder`. Once per boot, the first heartbeat that finds a console user launches `dor.zsh` to re-evaluate the deadline, because macOS may re-pad a past-due deadline at login (`setPastDuePaddedEnforcementDate … usersLoggedIn=1`). While an update is still required, that run moves `NextScheduledReminder` earlier for a pending threshold or aggressive-mode start, never later, and shows a reminder only when a threshold, aggressive mode, or Force mode is due. When the Mac is already compliant, or the reminder is suppressed, the run takes its normal outcome, such as the next baseline slot
- The support kill switch logs a notice and falls back to normal non-aggressive cadence
- Force mode bypasses quiet-period suppression and meeting-delay checks

**Configuration**:
- `AggressiveModePastDeadlineHours = 0-999` (default `2`; use a high value such as `720` to effectively suppress)
- `AggressiveModeFrequencyMinutes = 1-999` (default `20`)
- `PastDeadlineRestartBehavior = Off|Prompt|Force`
- `DaysPastDeadlineRestartWorkflow = 0-999` (default `2`)

---

### Phase 6: Apple DDM Enforcement (Declared or Padded Enforcement Time)
**Timeline**: At Apple's enforced restart/update event, whether at the declared deadline or a later padded enforcement timestamp

**What Happens**:
- 🍎 **Apple DDM takes control**
- 🔄 **Mac automatically restarts**
- 📦 **macOS update installs** (forced by Apple)
- 🚫 User cannot cancel or postpone
- ⏳ Process may take 30-60 minutes depending on update size

**DDM OS Reminder Role**:
- Script continues to run and evaluate update state until device is compliant
- After update completes and Mac restarts, script detects Mac is up-to-date
- Future runs exit silently until next DDM enforcement

**User Experience**:
1. Mac shows Apple's update screen
2. Progress bar displays installation status
3. Mac restarts automatically
4. User logs back in to updated macOS

---

## Configuration Matrix

| Window / Condition | Primary UX | Button 2 | Meeting Deferral | Trigger Behavior |
|--------------------|------------|----------|------------------|------------------|
| `> DaysBeforeDeadlineDisplayReminder` (default: `>60`) | No regular dialog (initial reminder if no recorded interaction since the current DDM declaration was detected; then periodic via `OutsideDisplayWindowPeriodicReminderDays`) | N/A when no dialog | N/A when no dialog | Heartbeat daemon + `dor-starter` due check |
| `60` to `45` days before deadline (default) | Standard reminder | ✅ Enabled | ✅ Yes (if ≥36h to deadline) | Heartbeat daemon + `dor-starter` due check |
| `44` to `22` days before deadline (default) | Blurscreen reminder | ✅ Enabled | ✅ Yes (if ≥36h to deadline) | Heartbeat daemon + `dor-starter` due check |
| `21` to `2` days before deadline (default) | Urgent reminder | ❌ Disabled/hidden | ✅ Yes (if ≥36h to deadline) | Heartbeat daemon + `dor-starter` due check |
| `<36` hours before deadline | Urgent reminder | ❌ Disabled/hidden | ❌ No (ignored) | Heartbeat daemon + `dor-starter` due check |
| Configured minute thresholds before deadline | Final-minute threshold reminder | ❌ Disabled/hidden (by deadline threshold) | ❌ No (deadline window) | Exact `NextScheduledReminder` from `dor-state.plist` |
| Past deadline before aggressive threshold or with kill switch | Update-focused reminder continues | ❌ Disabled/hidden (by threshold) | ❌ No (deadline window) | Heartbeat daemon + `dor-starter` due check |
| Past deadline + aggressive mode + restart mode `Off` or not restart-eligible | Aggressive update-focused reminder | ❌ Disabled/hidden | ❌ No (deadline window) | Exact `NextScheduledReminder` after `Open Software Update` or dismissal |
| Past deadline + restart mode `Prompt` + eligible | Restart-only prompt dialog; aggressive cadence if active | Hidden | ❌ No (deadline window) | Exact `NextScheduledReminder` after dismissal when aggressive, otherwise heartbeat due check |
| Past deadline + restart mode `Force` + eligible | Restart-only forced loop (`--timer PastDeadlineForceTimerSeconds`) | Hidden | ❌ No (explicit bypass) | Re-displays after `PastDeadlineForceRedisplayDelaySeconds` until restart |
| Apple enforcement event | Apple-controlled restart/update | N/A | N/A | macOS/DDM enforcement |

## Customizing the Timeline

Most thresholds are configurable via Configuration Profile or local preferences:

### Via Configuration Profile (Recommended)

```xml
<key>DaysBeforeDeadlineDisplayReminder</key>
<integer>60</integer>

<key>DaysBeforeDeadlineBlurscreen</key>
<integer>45</integer>

<key>DaysBeforeDeadlineHidingButton2</key>
<integer>21</integer>

<key>QuietPeriodMinutes</key>
<integer>76</integer>

<key>OutsideDisplayWindowPeriodicReminderDays</key>
<integer>28</integer>

<key>DisableButton2InsteadOfHide</key>
<true/>

<key>MinutesBeforeDeadlineReminderSchedule</key>
<string>45,30,15,10,5</string>

<key>AggressiveModePastDeadlineHours</key>
<integer>2</integer>

<key>AggressiveModeFrequencyMinutes</key>
<integer>20</integer>

<key>PastDeadlineRestartBehavior</key>
<string>Off</string>

<key>DaysPastDeadlineRestartWorkflow</key>
<integer>2</integer>

<key>PastDeadlineRestartMinimumUptimeMinutes</key>
<integer>75</integer>

<key>PastDeadlineForceTimerSeconds</key>
<integer>60</integer>

<key>PastDeadlineForceRedisplayDelaySeconds</key>
<integer>5</integer>
```

### Via Local Preferences Plist

```bash
sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    DaysBeforeDeadlineDisplayReminder -int 60

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    DaysBeforeDeadlineBlurscreen -int 45

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    DaysBeforeDeadlineHidingButton2 -int 21

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    QuietPeriodMinutes -int 76

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    OutsideDisplayWindowPeriodicReminderDays -int 28

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    DisableButton2InsteadOfHide -bool true

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    AggressiveModePastDeadlineHours -int 2

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    AggressiveModeFrequencyMinutes -int 20

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    PastDeadlineRestartBehavior -string "Off"

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    DaysPastDeadlineRestartWorkflow -int 2

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    PastDeadlineRestartMinimumUptimeMinutes -int 75

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    PastDeadlineForceTimerSeconds -int 60

sudo defaults write /Library/Preferences/org.churchofjesuschrist.dorm \
    PastDeadlineForceRedisplayDelaySeconds -int 5
```

### Common Configurations

#### Conservative (Less Intrusive)
```
DaysBeforeDeadlineDisplayReminder = 30
DaysBeforeDeadlineBlurscreen = 14
DaysBeforeDeadlineHidingButton2 = 7
AggressiveModePastDeadlineHours = 720
AggressiveModeFrequencyMinutes = 20
PastDeadlineRestartBehavior = Off
DaysPastDeadlineRestartWorkflow = 2
```
- Later reminders
- Shorter blurscreen period
- More time with postponement option

#### Aggressive (More Urgent)
```
DaysBeforeDeadlineDisplayReminder = 90
DaysBeforeDeadlineBlurscreen = 60
DaysBeforeDeadlineHidingButton2 = 30
AggressiveModePastDeadlineHours = 1
AggressiveModeFrequencyMinutes = 10
PastDeadlineRestartBehavior = Prompt
DaysPastDeadlineRestartWorkflow = 1
```
- Earlier reminders
- Longer blurscreen period
- Earlier button removal

#### Balanced (Default)
```
DaysBeforeDeadlineDisplayReminder = 60
DaysBeforeDeadlineBlurscreen = 45
DaysBeforeDeadlineHidingButton2 = 21
AggressiveModePastDeadlineHours = 2
AggressiveModeFrequencyMinutes = 20
PastDeadlineRestartBehavior = Off
DaysPastDeadlineRestartWorkflow = 2
```
- 2-month warning
- 1.5-month blurscreen
- 3-week urgency escalation

## Visual Examples (See `images/`)

- `images/ddmOSReminder_swiftDialog_1.png` — Primary reminder dialog example
- `images/ddmOSReminder_swiftDialog_2.png` — Support info dialog example
- `images/ddmOSReminder_Demo.png` — Demo mode example
- `images/ddmOSReminder_Notification.png` — macOS notification comparison

---

## Additional Timeline Considerations

### Staged Updates
If macOS update is **pre-downloaded** to Preboot volume:
- Dialog shows "Good news! Update is ready to install"
- Installation time significantly reduced
- More likely user will proceed immediately
- Detection happens in all phases

### Excessive Uptime Warning
If Mac hasn't restarted recently (configurable threshold):
- Dialog adds warning: "Your Mac has been powered-on for X days"
- Recommendation to restart before updating
- Suppressed in restart-only mode and in specific low-uptime suppression paths

### Low Disk Space Warning
If free disk space below `MinimumDiskFreeGB` (fixed GB, not percentage):
- Dialog adds warning: "Only X GB available, may prevent update"
- User directed to free space before updating
- Applies to all phases where dialog displays, except restart-only (`Prompt` / `Force`) mode, which suppresses it

### Low Battery Warning
If the Mac is drawing from its internal battery below `MinimumBatteryPercentage` (default `50`; `0` disables):
- Dialog adds warning: "Your Mac's battery is at X%. Please connect your power adapter…"
- Charge is read on every run, so aggressive-mode redisplays reflect the current battery level
- Never shown on AC or UPS power, on Macs without an internal battery, or when the charge can't be read
- **Kept** in restart-only (`Prompt` / `Force`) mode, appended to the restart copy, because a restart does not charge the battery
- Messaging only: restart eligibility, timing, and suppression are unchanged

### Quiet Period
Between dialog displays (same day):
- Prevents excessive nagging
- Enforces minimum time between reminders
- Default: `QuietPeriodMinutes = 76`
- If a daemon-managed baseline run occurs before quiet period expires, it exits quietly and schedules exact redisplay at `lastInteraction + QuietPeriodMinutes`
- `Open Software Update` returns to baseline cadence immediately after the dialog, but the Button 1 return code still counts as recent interaction for subsequent quiet-period checks
- Bypassed in post-deadline `Force` mode
- Bypassed while aggressive mode is active; aggressive cadence is controlled by `AggressiveModeFrequencyMinutes`

### Meeting Deferral
Display-sleep assertion checks (`meetingDelay`) are availability controls, not absolute blockers:
- Used when at least 36 hours remain to deadline (rounded days remaining greater than `1`)
- Ignored within 36 hours of deadline
- Ignored in post-deadline `Force` mode

---

## FAQ

**Q: Can users bypass the reminders?**
A: During early phases (>21 days by default), users can postpone. In urgent phase (<=21 days by default), Button 2 is disabled/hidden. After the aggressive gate passes, dismissal schedules the next aggressive reminder. In post-deadline `Force` mode, dismissal loops until restart. Apple DDM enforcement still ultimately controls the final forced update/restart event.

**Q: What if user is on vacation during deadline?**
A: Mac updates at Apple's DDM enforcement event (which can be after the original deadline when macOS applies its padded enforcement date). User returns to an updated Mac. This is why early reminders remain important.

**Q: Can admin disable blurscreen?**
A: Not recommended, but theoretically possible by setting very low threshold. Blurscreen is key differentiator from Apple's subtle notification.

**Q: What if user needs to postpone due to critical work?**
A: User can postpone during early/medium phases. Within 36 hours of deadline, meeting deferral is ignored. If post-deadline restart `Force` mode is enabled and eligible, postponement is not available.

**Q: When does the post-deadline restart workflow start?**
A: Only when all gates pass: restart behavior not `Off`, deadline has passed by `DaysPastDeadlineRestartWorkflow`, update is still required, and uptime is at least `PastDeadlineRestartMinimumUptimeMinutes`.

**Q: How can support temporarily suppress aggressive mode?**
A: Create `/Library/Management/<rdnn>/dor-aggressive-kill` on the Mac. Remove that file when support work is complete so aggressive mode can resume if the Mac is still past deadline and below the required macOS version. Redeploying with Parameter 4 `All` or `Script` keeps the file; only `Uninstall` removes it.

**Q: How does this interact with Apple's own notifications?**
A: DDM OS Reminder supplements (not replaces) Apple's notifications. Apple's notification appears but is subtle. This provides prominent, configurable reminders with better visibility.

**Q: Can users postpone the update from Apple's final restart countdown?**
A: No. At the enforced deadline, macOS shows its own 1-minute restart countdown with a **Not Now** button. Clicking **Not Now** only dismisses the countdown; the Mac restarts and installs the update about 10 seconds later (observed on macOS 15 → 27 with a DDM-enforced deadline). DDM OS Reminder does not control Apple's notifications, so tell users ahead of time that **Not Now** in that countdown does not postpone the restart, and that saving their work before the deadline is the only way to avoid losing it.
