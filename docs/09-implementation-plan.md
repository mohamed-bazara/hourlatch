# 09 – Implementation plan (binding)

As of 19 Oct 2026. Basis: the answers in `08-open-questions.md`. This document is the specification the code follows. In
case of contradictions this document applies.

---

## 1. Basic decisions

### 1.1 Sandbox: off – a hardened app without network instead
The App Sandbox would block reading the window titles of other apps (Accessibility API). Categorization does not work
without this data. Therefore:

| Protection | Against |
|---|---|
| **Hardened Runtime** on (library validation, no foreign dylibs, no debugger on release builds) | other processes cannot hook into the app and abuse its screen/accessibility permissions |
| **No dependencies** except Apple frameworks (SQLite is part of macOS) | no foreign code that “phones home” |
| **No networking code** – checked automatically: source test (`PrivacyGuardTests`) + build step `scripts/privacy-check.sh`, which searches the finished program for networking symbols. The build fails if something is found | accidentally added network access |
| **Firewall rule** (e.g. LuLu): block all outgoing connections of the app | enforced by the system, independent of the code |
| **No interfaces to the outside**: no URL scheme, no AppleScript dictionary, no XPC services, no open ports | nobody can control the app remotely or query data |
| Screenshots only in memory, never on disk | no screen data in the file system |
| **No keyboard input** is read. Inactivity is only queried as “seconds since the last input” | passwords cannot be read along technically |

### 1.2 Storage location and backup
- **Working database:** `~/Library/Application Support/PrivacyTimeTracker/tracker.sqlite` (folder `0700`, file `0600`,
  SQLite `secure_delete=ON`, so deleted details are overwritten). Encrypted by FileVault.
- **Daily backup:** `~/Documents/.PrivacyTimeTracker.nosync/backups/`
  - hidden folder in Documents, so it is part of the Time Machine backup
  - the suffix `.nosync` keeps iCloud Drive from syncing the folder if Documents is in iCloud
  - the backup contains **no details** (no titles, URLs, paths), only long-term data
  - the last 14 backups are kept

### 1.3 Data retention (answer to question 1)

| Data | Retention |
|---|---|
| Screenshot | never stored (milliseconds in RAM) |
| OCR text | never stored (in RAM until classification) |
| **Details:** window title, full URL, file path, raw topic | **24 hours**, then deleted |
| **Long-term:** app, bundle ID, domain (e.g. `youtube.com`), area, project, activity, sanitized topic, times, states | permanent |
| **Learned rules** (e.g. “domain X → distraction”, “folder name Y → project Y”) | permanent, only keywords, no content |

Privacy zones (banking, passwords) never get details, not even for 24 h.

### 1.4 Local AI
- **Apple Foundation Models** (on-device model of Apple Intelligence). Runs on the Mac. The model is managed by the
  system and does not permanently occupy RAM in the app.
- **OCR:** Vision framework, local.
- **Screen capture:** ScreenCaptureKit, only a single image of the **active window**, scaled down, in RAM only.

---

## 2. Time model – final rules

| Rule | Value |
|---|---|
| Non-work app/site **> 60 s** in one go | **distraction** (shorter: ignored and counted toward the surrounding work) |
| Distraction **> 5 min** in one go | **break** |
| No input **> 3 min**, no background work | **away** (the whole idle time from the last input) |
| No input, but **background work** is running (Claude Code, Whisper, export …) | away only from **7 min**, work before that |
| Meeting (microphone/camera active + meeting app) | never away, whether or not there is input |
| Away **≥ 20 min** between two work phases *(assumption)* | **break** |
| Screen locked / asleep **≥ 5 min** between work phases *(assumption)* | **break** |
| Private but not distracting use (private Gmail, private Google Keep …) > 60 s | **personal** (no distraction, no work) |
| Unassigned time **≤ 5 min** between two segments of the same project | counts toward this **project** |
| First work phase **≥ 5 min** | **work start** |
| End of the last work phase | **work end**, everything after it is **leisure** |
| Day change *(assumption)* | **03:00** |

**States:** `work`, `meeting`, `distraction`, `personal`, `away`, `pause`, `offDuty` (leisure), `offline` (Mac off/app
not running).

**Activity type** (for statistics): implementation, meeting, meeting prep (work on the same project in the 30 min
before), meeting follow-up (30 min after), communication, research, planning, admin, other.

---

## 3. Categorization – rules

Order (the first matching level wins):

1. **Privacy zone** → fixed category (finance), no details, no OCR, no AI
2. **Custom and learned rules** (from corrections)
3. **Context rules:**
   - `localhost` / `127.0.0.1` / `*.local` / `*.test` → **work**, project = most recently used code project
     (VS Code/Cursor/Terminal of the last 30 min), **whatever the browser profile**
   - **Work** browser profile or Google account (Agency, Products) → work, organization = profile
   - **Personal** browser profile or Google account (Chrome profile “Alex”, Safari profile “Personal”) +
     Mail/Keep/Calendar → **personal**
   - YouTube → always a **distraction**; Spotify in the foreground → **distraction**
4. **Project from folders:** VS Code/Cursor workspace name, Terminal working directory, Git repo name, document path
   (Word/Excel/Finder) → **project = folder name** (usually the client's name)
5. **Default rules per app** (table in `06-categories.md`)
6. **Local AI** for everything that stays uncertain: app, title, domain, OCR text if needed, recent projects as context
7. **Fallback** for unclear research in a work context: work → Agency → **Other**, marked **“review”**

**Correcting:** everything uncertain appears under “Train”. One click assigns it to an area and project or marks it as
distraction/break. Where possible, a correction creates a **learned rule**. This is how the app learns the workflow.

**Organizations** (legacy, now areas): Agency, Products. Projects are created automatically from folder names and can be
assigned to an area.

---

## 4. Technical functions in order of implementation

The most difficult parts come first (AI, macOS access, rules). Interface and charts come later.

| # | Function | Module | macOS technology |
|---|---|---|---|
| 1 | Shared data types, settings, privacy zones | `TrackerCore` | – |
| 2 | Database, 24 h deletion, backup without details | `TrackerStorage` | SQLite3 (system) |
| 3 | Features from title/URL/path (domain, project, account, profile, search term) | `TrackerClassification` | – |
| 4 | Rule engine + default rules + learning from corrections | `TrackerClassification` | – |
| 5 | Time model: segments, idle intervals, day timeline, summary, project totals, CSV | `TrackerTimeModel` | – |
| 6 | Active app, window title, document path, URL from the web view, password field detection | `TrackerSystem` | NSWorkspace, Accessibility (AXUIElement) |
| 7 | URL from Safari/Chrome | `TrackerSystem` | Apple Events (AppleScript) |
| 8 | Detect the browser profile (profile name in the toolbar) | `TrackerSystem` | Accessibility |
| 9 | Inactivity, lock, sleep, Secure Input | `TrackerSystem` | CGEventSource, notifications, Carbon |
| 10 | Background work: Claude Code (modification time of the session files in `~/.claude/projects`, **timestamps only, never content**), processes with CPU load (Whisper, ffmpeg, export …) | `TrackerSystem` | file system metadata, libproc |
| 11 | Meeting detection: microphone/camera in use + Zoom/Meet | `TrackerSystem` | CoreAudio, CoreMediaIO |
| 12 | Calendar: current event → project | `TrackerSystem` | EventKit |
| 13 | Check/request permissions | `TrackerSystem` | AX, ScreenCaptureKit, Apple Events, EventKit |
| 14 | Local AI classification | `TrackerIntelligence` | FoundationModels |
| 15 | OCR of the active window (only if allowed) | `TrackerIntelligence` | ScreenCaptureKit + Vision |
| 16 | Tracking engine (connects everything, every 5 s, queue for the AI) | App | – |
| 17 | Minimal interface: menu bar, today, review, diagnostics, settings, CSV export | App | SwiftUI |
| later | Timeline, charts, week/month statistics | App | Swift Charts |

## 5. Permissions

| Permission (System Settings → Privacy & Security) | What for | Required? |
|---|---|---|
| **Accessibility** | window title, document path, browser profile, password field detection | yes |
| **Automation** → Safari, Google Chrome | URL of the active tab | recommended |
| **Screen & System Audio Recording** | OCR of the active window | optional (AI refinement only) |
| **Calendar** (full access) | assign meetings to projects | optional |
| Microphone/camera | **not needed**: the app only checks *whether* a device is in use, not the content | – |
| Input Monitoring | **not needed**: no keyboard input | – |

Entitlements (Hardened Runtime): `com.apple.security.automation.apple-events`,
`com.apple.security.personal-information.calendars`.

## 6. Resource budget

- Sampling every **5 s** (only active app + title + idle time, in the microsecond range)
- Browser URL only on a switch or every 10 s at most; profile detection only once per window
- Process/CPU check every 15 s; Claude Code files every 15 s (modification times only)
- AI only for unclear contexts, one request at a time, results cached for 24 h
- OCR only if the AI is unsure without screen content, every 2 min at most, image scaled down to ≤ 1600 px width
- **Goal:** app < 150 MB of RAM in continuous operation, CPU < 1% on average

## 7. Project structure (code)

```
Hourlatch/                       ← app target (SwiftUI, tracking engine, interface)
TrackerKit/                      ← local Swift package, testable with `swift test`
  Sources/TrackerCore            ← data types, settings, privacy zones
  Sources/TrackerStorage         ← SQLite
  Sources/TrackerClassification  ← features, rules, learning
  Sources/TrackerTimeModel       ← segments, time model, evaluation, CSV
  Sources/TrackerSystem          ← macOS access (collectors, permissions)
  Sources/TrackerIntelligence    ← Foundation Models, OCR
  Tests/…                        ← tests per module + PrivacyGuardTests
Config/Hourlatch.entitlements
scripts/privacy-check.sh         ← build step: networking symbols in the program → error
```

## 8. One-time setup by the user
1. In Xcode → Settings → Accounts add your own Apple ID (free “Personal Team”) and select it in the target. Without a
   stable signature macOS asks for the permissions again after every new build.
2. Grant the permissions from section 5 on first start.
3. Optionally create a firewall rule for Hourlatch: “Block – all connections”.
4. Under Settings in the app: enter the names of the browser profiles and the personal/work Google accounts.
