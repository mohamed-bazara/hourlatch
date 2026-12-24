# 02 – Requirements

Priorities: **MVP** = first usable version · **V2** = afterwards · **Later** = nice to have

## A. Tracking (runs in the background)

| # | Requirement | Prio |
|---|---|---|
| A1 | Record the active app (foreground) and switches with timestamps | MVP |
| A2 | Read the window title of the active app | MVP |
| A3 | Read the URL or domain of the active tab in Safari, Chrome and Orbit | MVP |
| A4 | Detect inactivity (no keyboard/mouse), configurable threshold | MVP |
| A5 | Detect screen lock, sleep, wake and shutdown | MVP |
| A6 | Detect meetings (Zoom, Google Meet): inactivity does **not** count as away there | MVP |
| A7 | Read screen content with OCR, only if title/URL are not enough | V2 |
| A8 | Detect whether something is running in Terminal/VS Code (e.g. Claude Code), even without typing | V2 |
| A9 | Do **not** count background audio (Spotify playing) as a distraction, only foreground time | MVP |

## B. Categorization

| # | Requirement | Prio |
|---|---|---|
| B1 | Every span of time gets: app → category → (optional) project/client | MVP |
| B2 | Rule-based: app, domain and keywords in the title → category/project | MVP |
| B3 | Local AI model for cases no rule covers | V2 |
| B4 | Manual correction in the timeline; a correction becomes a rule or a learning example | MVP (correction) / V2 (learning) |
| B5 | Discard raw data after categorizing | MVP |
| B6 | Productivity rating per category: productive / neutral / distracting | MVP |

## C. Time model (details in `05-time-model.md`)

| # | Requirement | Prio |
|---|---|---|
| C1 | States: work, distraction, away, break, leisure, meeting | MVP |
| C2 | Determine the start and end of the day automatically | MVP |
| C3 | Ignore short distractions (e.g. skipping a song), count longer ones | MVP |
| C4 | Recognize “idle although the app is open” as away | MVP |

## D. Interface

| # | Requirement | Prio |
|---|---|---|
| D1 | Menu bar icon: current status, today's work time, pause/focus switch | MVP |
| D2 | Day timeline (as in Rize): colored blocks across the day, clickable | MVP |
| D3 | Day overview: start, end, work time, breaks, number/duration of distractions | MVP |
| D4 | Project overview: time per client/project, split by activity (meeting, implementation …) | MVP |
| D5 | Charts: top apps, categories, trend over weeks | V2 |
| D6 | Settings: categories, projects, rules, thresholds, exceptions | MVP |

## E. Export and data

| # | Requirement | Prio |
|---|---|---|
| E1 | CSV export: raw segments (start, end, app, category, project, state) | MVP |
| E2 | CSV export: day summaries, project totals | MVP |
| E3 | Selectable period for the export | MVP |
| E4 | Delete all data or certain periods | MVP |
| E5 | Local backup as a file | Later |

## F. Non-functional

| # | Requirement |
|---|---|
| F1 | No network connections, enforced technically (see `04-privacy.md`) |
| F2 | App RAM in continuous operation < 200 MB; AI model loaded only when needed |
| F3 | CPU when idle < 1%, event-driven sampling instead of a busy loop |
| F4 | Starts automatically at login |
| F5 | Database encrypted or readable only by the current user |
