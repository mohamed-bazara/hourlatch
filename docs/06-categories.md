# 06 – Areas, activities and apps

> **Since December 2026 (`11-areas.md`):** the 14 fixed categories are no longer the main axis. Time is assigned to
> **area → project + activity**, plus a short permanent topic. Categories still exist internally as a hint from the
> built-in rules (the activity is derived from them) and as a fallback for time without an area. For browsers the
> **domain** decides, not the app.

## Areas (initial values, changeable under “Areas & Projects”)

| Area | Kind | Counts as | Examples |
|---|---|---|---|
| Agency | work | productive | client projects, agency |
| Products | work | productive | own products |
| Personal Hobbies | personal | neutral | music, private projects, educational videos |
| Personal Media | personal | distracting | YouTube, streaming, social media, Spotify in the foreground |
| *Unassigned* | – | (by category) | everything without an area yet → “Train” |

Areas have a color and a symbol and can be reordered, archived and (as long as no time is recorded) deleted.

## Activities

| Activity | Typical source |
|---|---|
| Implementation | VS Code, Terminal, Word/Excel, design, AI assistance |
| Meeting | Zoom, Google Meet, calendar event |
| Prep/follow-up | notes/documents shortly before/after a meeting (from the calendar) |
| Communication | Mail, Gmail, chat |
| Research | browser (by domain) |
| Planning | Notion, calendar, Keep |
| Admin | banking, finance, system settings, Finder |
| Learning | courses, educational videos |
| Consumption | entertainment, social media |
| Other | everything else |

## How the assignment is made

1. **Privacy zones** always win (no titles, no AI, no topic).
2. **Personal rules:** manual correction, custom and learned rules (from “Train”), project hints (folder, keyword,
   domain, calendar keyword) → area, project, activity.
3. **Built-in rules, browser profiles, Google accounts** only make a suggestion (activity, possibly a work area).
4. **Local AI** (“balanced”): every new context ≥ 30 s without a personal rule is evaluated once and answered with area,
   project, activity and topic.
5. Uncertain time ends up under **“Train”**; an assignment there applies retroactively and becomes a rule where possible.

## Apps → initial suggestion

| App | Activity / area | Note |
|---|---|---|
| Safari, Google Chrome, Orbit | by domain | URL via AppleScript; profile/account determines the work area |
| Claude | Implementation | project and topic via title/AI |
| Finder | Admin | project via the folder path in the title |
| Zoom, Google Meet | Meeting | project via the calendar keyword of the event |
| Google Keep, Notion, Notion Calendar | Planning | project via page title/keyword |
| Terminal, VS Code | Implementation | project via folder/workspace in the title |
| Mail | Communication | area via account |
| Microsoft Word, Excel | Implementation | project via file name/folder |
| Banking app | Admin | privacy zone: never OCR, no topic |
| Spotify | Consumption → Personal Media | foreground time only |
| YouTube (domain) | Consumption → Personal Media | educational videos can be moved retroactively under “Train” |

## Projects

Projects belong to an area and are maintained under “Areas & Projects” (name + area are enough). Optional detection
hints: keywords, folders, domains (also with a path, e.g. `github.com/agency`), calendar keywords and a short description
for the AI. Projects from project folders are still created automatically in the default work area.
