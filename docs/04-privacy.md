# 04 – Privacy concept

Goal: **no data leaves the Mac.** This should be verifiable, not just a promise.

## 1. No network

| Measure | Effect |
|---|---|
| No networking code: no `URLSession`, no analytics/crash SDKs, no dependencies with network access | basic rule |
| Automatic check (script/test) that searches the source for networking APIs and raises an alarm | prevents accidents |
| Block outgoing connections of the app in a firewall (e.g. LuLu or Little Snitch) | enforced by the system, independent of the code |
| With a sandbox: do **not** set the `network.client` entitlement | the system blocks all network access |

**Sandbox trade-off:** the App Sandbox would be the strongest protection because the system forbids network access. But
it blocks reading the window titles of other apps. Possible ways:
- **a)** Sandbox off, network blocked by a firewall rule, plus the code check (simple, chosen)
- **b)** Two processes: a small helper without a sandbox reads only titles and idle status; the sandboxed main app
  without network does classification and storage (cleaner, more work)

## 2. Local AI

- Apple Foundation Models runs on the device. **No** Private Cloud Compute, no external APIs.
- Alternatively MLX with a locally stored model. The model would be downloaded once and by hand, never by the app.

## 3. Volatile raw data

- Screenshots are never written to disk, only processed in memory and released immediately.
- OCR text is discarded after classification.
- Logs never contain titles, URLs or OCR text.
- Learning stores **rules** (“title contains ‘Client X’ → project X”), no screen content.
- Window titles, URLs and file paths are kept as a detail for **24 h** at most (table `segment_details`) and then
  deleted. They never end up in backups or exports.

### Permanent topic (decision of 9 Dec 2026)

So that evaluations can say *what* the work was about, a **short, sanitized topic** is stored permanently per segment
(column `segments.topic`), e.g. “Research: solar storage”.

- Only topics from the **local AI** are stored permanently, never a window title, a search query, a URL or OCR text.
- Every topic passes through `TopicSanitizer.persistent`: email addresses, URLs, phone, account and other long numbers
  are removed, at most **5 words** remain. The AI is told not to mention names.
- Privacy zones and private windows never get a topic; if a segment becomes a privacy zone later, its topic is deleted.
- The topic is long-term data like app and domain, so it is also part of **backups** and the **CSV export** (column
  “Topic”). Window titles, URLs, paths and OCR text never end up in an export.
- During the migration (schema v2) only AI topics of the last 24 h that still existed were taken over.

### Local AI “balanced”

- Every context that no *personal* rule (custom/learned rule, project hint) decides and that is in front for ≥ 30 s is
  evaluated once by the local AI. Never privacy zones and private windows.
- The request also contains the names of the areas (with kind) and of the projects with a shortened description
  (≤ 80 characters) and up to 3 keywords – in memory only, never logged.
- The AI cache (`llm_cache`) still stores only the derived result under a hash of the context and is deleted after 24 h.
- No AI and no OCR while the user is away (idle from the away threshold), the screen is locked or the battery is below
  20% without a charger (local IOKit query, at most once per minute).
- The title of the current calendar event is compared with the projects' calendar keywords in memory only and never
  stored.

## 4. Stored data

- SQLite file in `~/Library/Application Support/PrivacyTimeTracker/`, readable only by the current user
- FileVault is the basic encryption; SQLCipher optionally on top (open)
- Exclude the folder from Time Machine or iCloud? (open)
- One click: “Delete Everything” – deletes segments, details, projects, rules and the AI cache; the areas are reset to
  the four default areas (areas created from old organizations may carry client names). Settings are kept.

## 5. Exceptions (privacy zones)

- List of apps/domains that are **never** read with OCR (e.g. banking, password managers, private chats)
- This time is only counted as “app X, area/activity”, without a topic
- Incognito/private windows: not read
