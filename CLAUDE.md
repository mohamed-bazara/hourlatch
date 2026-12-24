# CLAUDE.md

**Hourlatch** (formerly “Privacy Time Tracker”, then “Eigenzeit”): purely local macOS time tracker (Swift/SwiftUI).
Concept in `docs/`. Before making changes, read `docs/01-vision.md`, `docs/04-privacy.md` and the answered questions in
`docs/08-open-questions.md`.

## Hard rules

- **No network access.** No `URLSession`, no `Network.framework`, no SDKs with telemetry, no dependencies that phone
  home. No cloud AI APIs.
- **Raw data is volatile:** never write screenshots to disk; do not log OCR text, titles or URLs.
- **Frugal:** event-driven instead of busy loops; AI/OCR only when needed.
- macOS and Apple Silicon only.

## Way of working

- Implement in small steps along `docs/07-roadmap.md` and update the checkboxes there.
- Everything is in English: interface, docs, code, comments, commit messages.
- **Nothing personal in the repo:** no real clients, accounts, banks, profiles or usage data in code, tests, docs or
  screenshots. The example areas are called “Agency” and “Products”; real values exist only in the local database.
- The bundle ID and the data folders keep the old name (`PrivacyTimeTracker`), otherwise permissions and data are lost.
- Databases from the German version contain “Sonstiges” and “Privater Konsum”. The code must keep recognizing both
  (`legacyCatchAllName`, `legacyConsumptionAreaName`).
