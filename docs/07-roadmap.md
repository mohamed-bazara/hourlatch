# 07 – Roadmap

Step by step, over several sessions. Every phase ends with something that is really usable.

> **Updated 19 Oct 2026:** the order now follows `09-implementation-plan.md`, section 4. The difficult parts come first
> (AI, macOS access, rules, time model), then the interface.
>
> **As of 20 Oct 2026:** all modules in `TrackerKit` plus the tracking engine are built. The interface follows
> `10-design.md`. Screenshots of all views with demo data: `scripts/snapshots.sh`.

> **As of 10 Dec 2026:** change to **area → project + activity** with a permanent short topic, “Train” instead of
> “Review”, Today/Week in area colors, new menu bar panel and CSV with area/project/activity/topic (steps 1–7 in
> `11-areas.md`). CPU/RAM measured over a day on 23 Dec 2026, within the goal (values in `11-areas.md`, “Resources”).

> **As of 24 Dec 2026:** renamed to **Hourlatch**, everything translated to English, new clock logo, PolyForm Shield
> license.

## Phase 0 – Foundation
- [x] Answer the open questions (`08-open-questions.md`)
- [x] Clean up the Xcode project: macOS only, bundle ID, sandbox off + Hardened Runtime
- [x] Create the code structure (Swift package `TrackerKit` with 6 modules)
- [x] Network check: build step `scripts/privacy-check.sh` + `PrivacyGuardTests`

## Phase 1 – Tracking (MVP core)
- [x] Menu bar app, start at login
- [x] AppWatcher, IdleWatcher, SystemWatcher (`SystemMonitor` + tracking engine every 5 s)
- [x] SQLite storage with segments
- [x] Simple list for “today” to check whether the data is right
- **Test:** measure RAM/CPU – done on 23 Dec 2026 over a day: about 0.7% CPU, 122 MB (details: `11-areas.md`,
  “Resources”)

## Phase 2 – Context and rules
- [x] Window titles (Accessibility), browser URL (AppleScript)
- [x] RuleEngine with initial rules from `06-categories.md`
- [x] Create projects, keyword rules – “Areas & Projects”: project with area, keywords, folders, domains, calendar
      keywords and AI description; rules come from “Train”
- [x] Time model: work, distraction, away, break, leisure, start/end of the day

## Phase 3 – Interface
- [x] Day timeline – deliberately plain instead of Rize style: day bar with hour marks and details on hover (“Today”),
      thin day strip in the menu bar panel
- [x] Day and project overview – key figure cards, projects and apps/sites as bars, detail view (time per week,
      activities, meetings)
- [x] Manual correction → becomes a rule (“Train”: grouped by context, one click on area/project, retroactive; also
      “Belongs to…” in Today and in the menu bar)
- [x] CSV export – as a sheet from the toolbar (Week/Areas & Projects) and “File → Export…” (⌘E); columns area, project,
      activity, topic; summary per area/project
- [x] Areas: day bar in area colors, tree area → project → activity → topic, menu bar with the current area and totals
- [x] Fixed project “Other” per area: assignment to projects only, existing data moved (schema v3, see `11-areas.md`)
- [x] Short unassigned gaps within the same project count toward it automatically (`05-time-model.md`)
- [x] Design according to `10-design.md`: app icon, menu bar symbol (paused/warning), accent color, one state palette,
      settings window with tabs, sections via ⌘1–⌘4

## Phase 4 – Local AI
- [x] Foundation Models for unclear segments – “balanced” (every context without a personal rule, once per context), with
      areas/projects in the prompt and protection when locked/away/battery < 20%
- [ ] Learning from corrections (similarity/embeddings) – rules from corrections: yes; similarity/embeddings: open
- [x] OCR for cases without a meaningful title, with privacy zones

## Phase 5 – Evaluation
- [x] Charts (week/month, top apps, distraction patterns) – “Week”: time per day by area, topics, work window, strongest
      time of day, sources of distraction, comparison with the previous period (arrows)
- [x] Focus statistics – focus sessions from 25 min, longest per day and in the period, time in focus
- [x] Insights: 3–5 automatically computed sentences (local, without AI), e.g. strongest time, avg. work start
- [ ] Check with real data over several weeks whether sentences and thresholds fit

## Open privacy points (check on the device)
The app follows “when in doubt, do not read”: title, address (except host), AI and OCR stay off as long as something is
not ruled out with certainty. This costs accuracy, never privacy.

- [ ] **Safari private windows** cannot be detected via AppleScript. Detection uses the toolbar (Accessibility):
      “Private Browsing” / “Privates Surfen” → private. A Safari window only counts as normal if it shows a registered
      profile name. A label that reads exactly “Private”/“Privat” is ambiguous (badge or profile) and is withheld – a
      Safari profile with that name therefore gets no titles/AI/OCR. Remedy: rename the profile (e.g. “Personal”) and
      add it in Settings.
- [ ] **Chrome without the Automation permission** (or another browser): no address, Incognito not reliably detectable →
      title/AI/OCR stay off. Grant Automation for Chrome.
- [ ] **Without Accessibility** no profile/private window detection in Safari → Safari with host only.
- [ ] **Bank domains:** German savings banks are protected by the word “sparkasse” (plus haspa, ksk, spk), other banks
      only by their domain – add your own bank under “Privacy Zones” in Settings.
- [ ] **OCR window choice** by the exact window title; after the capture the app checks whether the same window (title,
      tab, address) is still in front, otherwise the text is discarded.
- [ ] Also block outgoing connections at the system level (LuLu or a pf rule, see `04-privacy.md`);
      `scripts/privacy-check.sh` and `PrivacyGuardTests` are only tripwires.
