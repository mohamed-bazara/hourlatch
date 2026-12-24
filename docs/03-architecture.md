# 03 – Architecture

> **As of 10 Dec 2026:** after the change to areas (`11-areas.md`). Technology: SQLite directly (no GRDB/SwiftData),
> Swift package `TrackerKit` with the modules TrackerCore, TrackerSystem, TrackerClassification, TrackerIntelligence,
> TrackerStorage and TrackerTimeModel, plus the app (tracking engine + SwiftUI).

## Technology

- **Language/UI:** Swift + SwiftUI, macOS-only app (Apple Silicon)
- **Form:** menu bar app (`MenuBarExtra`) plus a main window for the timeline and evaluations
- **Storage:** SQLite (directly via the C API, no third-party package) in Application Support, schema v3 with areas
- **Charts:** Swift Charts
- **Local AI:** Apple *Foundation Models* framework (on-device model of Apple Intelligence) as the first choice;
  alternative: a small model via MLX. For similarity search: `NaturalLanguage` embeddings
- **OCR:** Vision framework (`VNRecognizeTextRequest`), runs locally
- **Screen capture:** ScreenCaptureKit (single images, no video)

## Modules

```
┌──────────────────────────────────────────────────────────────┐
│  Collector (background)                                      │
│   ├─ AppWatcher        NSWorkspace: active app, switches     │
│   ├─ WindowWatcher     Accessibility API: window title       │
│   ├─ BrowserWatcher    AppleScript: URL of the active tab    │
│   ├─ IdleWatcher       CGEventSource: seconds without input  │
│   ├─ SystemWatcher     lock, sleep, wake                     │
│   └─ ScreenSampler     ScreenCaptureKit + Vision OCR (V2)    │
│              │  volatile "RawObservation" (in RAM only)      │
│              ▼                                               │
│  Classifier                                                  │
│   ├─ RuleEngine        custom/learned rules, project hints   │
│   │                    (folder, keyword, domain, calendar),  │
│   │                    built-in rules                        │
│   ├─ ResourceGuard     no AI/OCR when locked, away or on     │
│   │                    battery below 20%                     │
│   └─ LLMClassifier     Foundation Models, "balanced":        │
│                        every new context ≥ 30 s without a    │
│                        personal rule, once, cached           │
│              │  result: area, project, activity,             │
│              │  short topic, confidence                      │
│              ▼  raw data is discarded here                   │
│  SessionBuilder        segments → states (time model)        │
│              ▼                                               │
│  Store (SQLite)        derived data only                     │
│              ▼                                               │
│  UI: menu bar · Today · Week · Areas & Projects ·            │
│      Train · Export                                          │
└──────────────────────────────────────────────────────────────┘
```

## Data flow and lifetime

| Data | Lifetime | Stored? |
|---|---|---|
| Screenshot (pixels) | milliseconds, only until OCR is done | never |
| OCR text | until classification | never |
| Window title / URL / path | 24 h at most (`segment_details`) | only as a detail, never in a backup/export |
| App name, bundle ID | permanent | yes |
| Domain (e.g. `notion.so`) | permanent | yes |
| Area, project, activity, start/end | permanent | yes |
| Short topic (≤ 5 words, sanitized, from the AI only) | permanent | yes (`segments.topic`) |
| AI result per context | 24 h (`llm_cache`, hashed key) | derived result only |
| Learning examples from corrections | permanent | yes, as a rule (no plain text) |

## Data model (schema v3)

- `Area` – id, name, color, SF Symbol, kind (work/personal), counts as (productive/neutral/distracting), order,
  archived. Initially: Agency, Products (work), Personal Hobbies, Personal Media (personal).
- `Project` – id, name, areaId?, color, keywords, folders, domains, calendar keywords, description (for the AI),
  archived; `organization` stays readable as a legacy field.
- `Segment` – id, start, end, app/bundle ID, domain?, areaId?, projectId?, activity, topic?, categoryId (legacy field,
  a hint), scope, confidence, source (rule/AI/manual), reviewed. Without an area = “Unassigned”.
- `Rule` – id, condition (app/domain/host/folder/title word/profile/account, optionally a second one), areaId?, project?,
  activity?, priority, origin (custom/learned).
- `DayTimeline`/`DaySummary` – computed: states, area lane, allocation by area → project → activity → topic.
- Migration v1 → v2 is purely additive and can run repeatedly (organization → area, category → activity,
  entertainment/social → Personal Media).
- So is migration v2 → v3: every area gets its fixed project “Other” (`is_catch_all`), and time without a project moves
  there (see `11-areas.md`).

## Resource strategy

- **Event-driven:** app switches arrive as notifications. Window titles and idle status are queried only every ~5 s,
  which costs next to nothing.
- **OCR rarely:** only for a new context when the rules are unsure, at most every few minutes. Low resolution, active
  window only.
- **LLM only when needed:** one request at a time, every context at most once (cached per context, 24 h), only after
  ≥ 30 s in the foreground, never when locked, away or on battery below 20%. The Foundation Models model is managed by
  the system and is not kept in the app's RAM.
- **Goal:** app < 200 MB of RAM, OCR/LLM peaks are short.

## Permissions (macOS)

| Permission | What for |
|---|---|
| Accessibility | Window titles of other apps |
| Screen Recording | Screenshot for OCR (V2) |
| Automation (Apple Events) | URL from Safari/Chrome/Orbit |

## Xcode project

- macOS only, sandbox off, Hardened Runtime (reading window titles through Accessibility needs this, see
  `04-privacy.md`). The build step `scripts/privacy-check.sh` fails on networking functions.
- The app logic (tracking engine, interface) has no test target of its own; `TrackerKit` is tested.
