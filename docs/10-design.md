# 10 – Design (binding for the interface)

As of 24 Dec 2026. Goal: a plain, native Mac app in Apple style with **a little** character of its own. No Rize clone,
no showing off.

## 1. Principles

- **Native first:** standard SwiftUI controls, SF Pro, SF Symbols, system materials, automatic light/dark. No custom
  fonts, no third-party libraries. Charts only with **Swift Charts**.
- **Character only from three things:** an accent color, the app icon and a calm palette of state colors.
- **Calm:** plenty of white space, few borders, numbers in `monospacedDigit`, at most 4 key figures side by side.
- **Every number answers a question** (“When did I start?”, “Where did the time go?”). Whatever answers no question goes.
- Language: English, short, no jargon in the interface.

## 2. Colors

| Role | Light | Dark |
|---|---|---|
| **Accent** (“sage teal”), also the color of *work* | `#12806C` | `#3CC4A4` |

| State | Color |
|---|---|
| Work | accent |
| Meeting | `.indigo` |
| Distraction | `.red` |
| Personal | `.purple` |
| Break | `.yellow` |
| Away | `.gray` |
| Leisure | `.secondary` at 25% opacity, hatched (otherwise it looks like the empty track); as a symbol/dot color `.secondary` |
| Offline | no fill (background only) |

The colors are defined in **one place** (`Palette`) and used everywhere.

## 3. App icon and menu bar symbol

- **App icon:** a clock, recognizable at first glance. Night blue gradient (`#3D5BD9` → `#17205E`), warm white ring with
  four hour marks and hands at 10:10. The arc from twelve o'clock to the minute hand is amber (`#FFB84D`): the time being
  measured. Flat, no gloss, no text. Small sizes get heavier strokes and lose the hour marks.
- **Menu bar:** the same idea as a single-color template symbol (closed ring + hands). Optionally today's work time next
  to it (“3:25”) – setting “Show work time in the menu bar”, **on** by default. Paused: symbol with pause bars; missing
  permission: warning triangle.
- Both are drawn by `scripts/make-app-icon.swift`.

## 4. Structure

### Menu bar panel (click on the symbol), width ~320 pt
1. Header: state capsule (e.g. “Work”) + “since 14:05”.
2. **Current context, large:** symbol and name of the area in its color, below it the project (own line, truncated in the
   middle) and “activity · app” (the activity is never truncated), on the right the quick switch **“Belongs to…”** (areas
   with a project submenu, distraction, break). It sets the manual correction for the open context, applies to its
   segments of today that are still known and becomes a rule where possible. Dimmed for privacy zones; hidden while
   paused. Opening the panel activates the tracker itself – while it is open, the previous context continues (the
   tracker does not become the current context and is never the target of “Belongs to…”).
3. Large number: **work today** “5:42 h”, below it a thin **day strip** (today's blocks in state colors).
4. **Areas today:** at most four rows with a small bar in the area color and the duration (largest first, “Unassigned”
   last, from 1 min) – computed like the tree in “Today”. “Unassigned” is never pushed out: if there is ≥ 1 min of it,
   the list shows the three largest areas plus “Unassigned”.
5. Three small key figures: longest focus · distractions · breaks.
6. A hint line only when needed: “Train 3 contexts →”, missing permission, backup error.
7. Footer: pause menu (15 min / 1 h / until I resume) or “Resume”, “Open Overview” (⌘O), gear menu with “Settings…” (⌘,)
   and “Quit” (⌘Q).

### Main window (“Overview”) – sidebar with only four entries
| Entry | Content |
|---|---|
| **Today** | evaluation of a day (day back/forward) |
| **Week** | week / month / free period: time by area, project and topic, patterns and insights |
| **Areas & Projects** | areas with their projects and hours of this week; create, edit, reorder (docs/11) |
| **Train** | time with an uncertain assignment, grouped by context, one-click assignment (badge = groups) |

At the bottom of the sidebar: a small status line (“Tracking” / “Paused until 15:30”).
**Export** = toolbar button in Week and Areas & Projects and the menu command “File → Export…” (⌘E), opens a sheet.

### Settings window (⌘,), tabs
| Tab | Content |
|---|---|
| **General** | start at login, work time in the menu bar, day change, thresholds (distraction, break, away …) |
| **Detection** | default work area, catch-all project, browser profiles and Google accounts (with work area), project folders, learned rules (area · project · activity); projects themselves under “Areas & Projects” |
| **Privacy** | privacy zones, local AI (“Ask AI only after”, explanation “AI use: balanced”), OCR, calendar, retention, backup, “Delete all data” |
| **Permissions** | status + request buttons, AI availability, live view “What the App Sees Right Now” (diagnostics) |

## 5. Screens in detail

### Today
- Header: “Today, Mon 20 Oct” with ‹ › and a “Today” button in the toolbar.
- **Day bar** (full width): time axis from the first to the last active moment. On top the **area lane** in area colors
  (adjacent time of the same area merged, also across app switches), time without an area hatched gray (in a different
  direction than the leisure hatching). Below it a thin **state lane** (work/meeting/break/distraction/away/leisure). The
  area lane shows *what* you did, the state lane *how it counts*: a long distraction that counts as a break stays in the
  area lane (e.g. “Personal Media”). Gaps are only absence, offline time and breaks without app activity. Hovering shows
  time · area · project · activity · state · app/site. Legend: areas in the card header, states below the bar.
- **Four cards:** work time (+ start–end) · focus (longest session + number of focus sessions ≥ 25 min) · distractions
  (number · duration) · breaks (number · duration).
- **Where the Time Went** (main element, full width): tree area → project → activity, every row with duration, share of
  its parent (%) and a thin bar. Areas open, projects closed (with their two largest activities as a subtitle);
  activities show their topics. “Unassigned” (with “No Project”) comes last. Counts all active time (also personal),
  like “Areas & Projects”.
- **Topics** and **Apps and Sites** (two columns): permanent topics with their project; apps/sites.
- **All Segments** (collapsible): list of blocks with an area stripe, app icon, “area · activity”, right-click “Belongs
  to…” (see Train).

### Week (replaces “History”)
- Period: week / month with ‹ ›, or “Period” with two date fields (compared with the same number of days before).
- Key figures (work time, avg. per workday, avg. work start, avg. distraction) with arrows against the previous period.
- **Time per Day**: stacked bars by area (all active time, “Unassigned” hatched on top); hovering lists the areas.
- **Areas** (with the three largest projects) and **Topics** side by side. Arrow at the area = time per day with data
  compared with the previous period, so a running week does not look like “less”.
- **Insights**: 3–5 locally computed sentences.
- **Work Window**, **Strongest Time of Day**, **Focus** and **Sources of Distraction**.

### Areas & Projects (docs/11)
- List: areas in their order (drag & drop), each with a symbol in a tinted circle, name, “Work · productive” and hours of
  this calendar week; indented below their projects (color dot, name, hours). Then “Unassigned” and – collapsed –
  archived items with “Restore”.
- Toolbar: “New Area”, “New Project”. Right-click: edit, move to, archive.
- **Area sheet:** name, work/personal, “Counts as” (productive/neutral/distracting), color (fixed palette), symbol (small
  grid). Archive; delete only as long as no time is recorded.
- **Project sheet:** name + area are enough. “Detection” collapsed: keywords, folders (folder picker), domains, calendar
  keywords, short description for the AI. A new area takes the recorded time along.
- **Project detail:** total (first–last day), this week, meetings; hours per week (up to 12 weeks), activities, top
  topics, detection hints.
- **Area detail:** this week, total, number of projects; time by project (week/total).

### Train
- Toolbar: period (Today / This Week / Last Week, default: this week), refresh.
- Header: “87% of this week reliably assigned” with a thin bar and “2:00 h left to train”.
- Uncertain = not reviewed and without an area, built-in rule/fallback only, or confidence < 0.6. Privacy zones do not
  appear and are not counted.
- Cards sorted by time, one per context (app + domain + permanent topic): app icon, topic/domain, number of segments,
  duration, “So far: area · project · activity”.
- Areas as buttons with an arrow: click = the area's “Other”, arrow = a project of this area. Activity optional,
  “…” menu with distraction / break. The assignment applies retroactively to all segments of the group and becomes a
  learned rule (folder, domain or app; never a title; not for general domains such as YouTube).
- Today → “All Segments”: right-click “Belongs to…” with the same areas/projects.
- Empty state: “Everything assigned”.

## 6. Empty states and privacy in the interface
- Every view has a calm empty state (`ContentUnavailableView`).
- Titles/URLs only appear as long as the 24 h details exist. After that only app/domain.
- Demo data and screenshots for development run **only** with their own database (`PTT_DATABASE_PATH`) and never touch
  the real database.
