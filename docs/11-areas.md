# 11 – Areas, projects, activities and training

As of 9 Dec 2026.

## Starting point

In the first version, time was filed mostly by built-in app/domain rules and hardly by learned rules or the local AI. It
therefore ended up almost only in coarse categories – hardly more meaningful than Screen Time.

**Causes**
1. The model only knew fixed categories and projects with a loose “organization”, no areas of life.
2. Projects could hardly be set up (they were only created from folder names).
3. Built-in rules were “certain enough”, so the app never asked the AI. Safari/YouTube stayed “Entertainment”.
4. The topic (“what exactly”) was deleted after 24 h.
5. “Review” only asked “work/distraction/break/personal”, not “which area, which project”.

## Decisions (9 Dec 2026)

- **Structure: area → project + activity.** The 14 fixed categories are no longer the main axis.
- **Permanent topic:** a short, sanitized AI topic (≤ 5 words, without names/numbers/emails) is stored permanently.
  Window titles, URLs, paths and OCR text stay volatile or are kept for 24 h.
- **AI use: balanced.** Every new context that is in front for ≥ 30 s and is not settled by a *personal* rule
  (custom/learned/project) is evaluated once and cached per context.

## Data model

```
Area       id, name, color, symbol, kind (work | personal), counts as (productive | neutral | distracting),
           order, archived
 └ Project id, areaID, name, color, detection hints, archived
           Detection hints: keywords, folders, domains, app, calendar keyword, description (for the AI)
Activity   fixed short list: implementation, meeting, prep/follow-up, communication, research, planning, admin,
           learning, consumption, other
Segment    + areaID, + projectID, + activity, + topic (permanent, sanitized)
```

- Initial areas (changeable): **Agency**, **Products** (work), **Personal Hobbies**, **Personal Media** (personal), plus
  “Unassigned” as a collecting basin.
- The time model stays: work/break/distraction/leisure now depends on the rating of the *area* instead of the category.
- Migration: existing segments are assigned once (organization → area, category → activity, entertainment/social →
  Personal Media). Old columns stay readable so that nothing is lost.

## Detection (pipeline)

1. Privacy zones (unchanged, always win)
2. Manual correction and custom/learned rules → area, project, activity
3. Project hints (folder, keyword in the title, domain, calendar event)
4. Built-in rules only provide **activity + suggestion**, no longer the final result for browsers and AI apps → the AI is
   asked there
5. Local AI (Foundation Models + OCR if needed) gets areas and projects with descriptions and answers with area, project,
   activity, topic, confidence
6. Uncertain → ends up in the training inbox

Resources: one AI request at a time, cache per context (domain + title pattern), OCR of the active window only, no request
when idle/battery < 20%. The goal stays < 200 MB of RAM and < 2% CPU on average.

## Training (“Train” instead of “Review”)

- **Grouped by context**, not per segment: “YouTube – music theory, 3 h this week, 14 segments”.
- One assignment = **one click** on area → project (optionally activity). Applies retroactively to all similar segments
  and becomes a rule.
- Sorted by time (biggest lever first). Visible progress: “87% of this week reliably assigned”.
- Quick correction directly in Today/timeline by right-click.

## Interface

Sidebar: **Today · Week · Areas & Projects · Train** (+ Settings).

- **Today:** day bar in *area colors* (state as a thin second lane), below it the tree area → project → activity/topic
  with hours; compact key figures.
- **Week/period:** stacked bars per day by area, top topics, comparison with the previous week.
- **Areas & Projects:** create/rename/color areas, drag & drop, create a project in a sheet (name + area are enough, hints
  optional). Project detail: total hours, by activity, by week, topics.
- **Menu bar:** current area/project large, quick switch “Belongs to…”.

## Implementation steps

1. [x] Data model + migration (areas, projects with area, activity, permanent topic) incl. tests
2. [x] Switch detection (rules → area/project, project hints, AI prompt with areas, escalation “balanced”) incl. tests
3. [x] Manage areas & projects (new page)
4. [x] Train (grouped inbox, retroactive, rule)
5. [x] New Today + Week (tree view, area colors)
6. [x] Menu bar, export (CSV with area/project/activity/topic), update docs 04/05/06
7. Completion and hardening
   - [x] Reviewed the whole diff (force unwraps, migration, empty area list, old categories as the main axis, dead code)
   - [x] Checked resources (no new busy loops, AI/OCR only through the guarded queue, bounded caches) – see “Resources”
   - [x] Release build (signed) successful
   - [x] Measured CPU/RAM over a real day (23 Dec 2026, result below)

## “Other” per area (23 Dec 2026)

Time in an area always belongs to a project. Every area has exactly one fixed project “Other” for this.

- A click on an area (Train, “Belongs to…”) = “Other” of this area, even if a different project was recognized before.
  “No Project” only exists for unassigned time.
- Storage automatically files new time with an area but without a recognized project there.
- It cannot be renamed, moved, archived or deleted and is created with every new area. If another project is deleted, its
  time goes to “Other”.
- Project names stay unique in the database (rules and evaluation work with the name). Internally the further ones are
  therefore called “Other <area>” (`projects.is_catch_all`); the interface and exports always show “Other”. Databases from
  the German version contain “Sonstiges <area>” instead; it is recognized and also shown as “Other”.
- “Other” is not searched for in titles or calendar entries and does not trigger meeting prep/follow-up.
- **Schema v3** adopts existing projects with these names, creates missing ones and files entries with an area but without
  a project there. Entries without an area stay “Unassigned”, rules stay unchanged.

## Resources

Goal from `01-vision.md`: app itself < 200 MB of RAM, low CPU load in the background; AI/OCR only briefly.

**What was checked (step 7)**
- No new busy loops. Still running are only: sampling (`sampleInterval`, with tolerance), hourly maintenance, refreshing
  Today/Train every 60 s **only while a window or the menu bar panel is visible**.
- AI and OCR run only through the queue and only after the guards (`ResourceGuard`): not with a locked screen, not when
  away, not on battery below 20%. The battery level is read at most once per minute, only when an evaluation is due (no
  timer).
- Caches in RAM are bounded: AI answers 300 contexts, features 3000 segments (and deleted with the 24 h details), at most
  500 segments per context, the context list is emptied at the day change, failed AI attempts are cleaned up hourly.

**Known costs**
- “Areas & Projects” rebuilds the timelines of **all** recorded days on every data change and every 5 minutes (while the
  page is open). This grows with the history; cache closed days/weeks if necessary.
- “Week/period” builds every day of the period and of the comparison period when loading (at most 93 days; from 32 days on
  no 5-minute reload).
- The menu bar panel and Today build a one-day overview (`AreaOverview`) on every draw; cheap, but measurable if the window
  stays open for long.

**Measurement of 23 Dec 2026** (installed release build of 10 Dec 2026)
- CPU: about 0.7% on average over the day.
- RAM: `footprint` 122 MB, peak 156 MB.
- The local AI computes in Apple's system services and is not included. GPU and Neural Engine were not measured.

**How to measure a day (local only, no data leaves the Mac)**
1. Process ID: `pgrep -x "Hourlatch"`
2. Log RAM (RSS in KB), CPU and accumulated CPU time every 5 minutes:
   `while sleep 300; do echo "$(date +%H:%M) $(ps -o rss=,%cpu=,time= -p <PID>)" >> ~/hourlatch-resources.log; done`
   The most meaningful value is the accumulated CPU time (`time`) in the evening divided by the runtime.
3. Real memory use (RSS includes shared pages): `footprint <PID>` or `vmmap --summary <PID>` in the morning, at noon and
   in the evening.
4. Activity Monitor → “Energy” tab: read “Energy Impact” and “12 hr Power” of the app.
5. Quick cross-check of single peaks: `top -l 5 -s 2 -pid <PID> -stats pid,cpu,mem,time`.

Rating: an average below ~1% CPU and a `footprint` permanently below 200 MB are within the goal. Peaks during an AI
evaluation or OCR are expected, but should fade after a few seconds.
