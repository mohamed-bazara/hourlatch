# 05 – Time model

How raw segments (“app X was in front from 9:02 to 9:17”) become an honest day.

> **The final thresholds are in `09-implementation-plan.md`, section 2** (distraction > 60 s, break for a distraction
> > 5 min, away after 3 min or 7 min with background work). The values below are the original draft.

> **Since the change to areas (December 2026, `11-areas.md`):** whether time counts as work, distraction or neutral
> depends on the segment's **area** (kind work/personal and “counts as” productive/neutral/distracting), no longer on
> the category. Without an area the category still decides as a fallback. See “Areas in the time model” below.

## States

| State | Meaning | Detection (proposal) |
|---|---|---|
| **Work** | working in a work area in the foreground, user active | area = work (or without an area: productive category) and input within the last ~2 min |
| **Meeting** | Zoom/Meet active, even without typing | meeting app/tab active or camera/microphone in use |
| **Distraction** | distracting area (e.g. Personal Media) in the foreground, **longer than the tolerance** | area counts as distracting and > tolerance in one go (skipping a song does not count) |
| **Away (idle)** | app open but no input | > 5 min without input, no meeting, nothing running |
| **Break** | absence **between** two work phases | away/locked ≥ 10 min and work continues afterwards |
| **Leisure** | everything after the end of the day (or before its start) | see below |

## Start and end of the day

- **Computer on** ≠ start of the day. Both are stored: “Mac opened 8:00” and “work started 8:52”.
- **Start of the day** = first work segment longer than ~5 min.
- **End of the day** = end of the last work segment that is not followed by more work (e.g. VS Code until 19:00, then
  only YouTube → leisure from 19:00, not a distraction).
- This is computed retroactively, because only later is it clear what “the last one” was.

## Example day

| Time | Raw data | Result |
|---|---|---|
| 8:00 | Mac opened | (before the start of the day) |
| 8:52 | project app opened, active | **start of the day**, work |
| 10:12–10:27 | VS Code in front, no input, nothing running | away (idle) |
| 12:00–12:30 | screen locked / no input | **break** |
| 14:15 | 7 min Spotify in the foreground | **distraction** (> 2 min) |
| 19:00 | last activity in VS Code | **end of the day** |
| 19:00–21:30 | YouTube | **leisure** |

## Special cases

- **Claude Code / Terminal is running without typing** → counts as work (the agent is working), up to 7 min
- **Reading without input** (e.g. a long document) → wrongly “away” after a while? Option: a longer threshold for
  reading apps, or a question on return (“Were you away?”)
- **Music in the background** → no distraction, only foreground time counts
- **Several displays** → only the focused window counts

## Areas in the time model

- All active foreground and meeting time belongs to an **area** (or “Unassigned”), optionally to a **project** in it,
  with an **activity** and optionally a short **topic**.
- Area of a segment: first its own area, else the area of its (active) project, else “Unassigned”. Archived areas get no
  new time.
- Short absorbed segments take over the neighbor's area; meeting time counts for the area of the meeting.
- **Time in between:** unassigned time of up to 5 min (adjustable, 0 = off) between two segments of the **same project**
  counts toward this project (example A → 3 min Finder → example A). Computed only, not stored, so it also works
  retroactively; “Train” does not ask about it. Personal time, reviewed time and privacy zones stay unchanged, another
  project in between ends the gap, distracting areas fill nothing.
- **Two lanes:** the area lane shows *what* was done, the state lane *how it counts*. A long distraction that counts as
  a break stays in the area lane (e.g. Personal Media).
- Personal areas never count as work time, even if they are rated productive (e.g. Personal Hobbies with the activity
  “Learning”).

## Activities

A fixed short list (independent of the area):

- **Implementation** – VS Code, Notion, design etc. in the context of project X
- **Meeting** – Zoom/Meet, calendar event with client X
- **Prep/follow-up** – notes/documents about client X shortly before/after a meeting (derived from the calendar)
- **Communication** – mail, chat with client X
- **Research**, **Planning**, **Admin**, **Learning**, **Consumption**, **Other**
