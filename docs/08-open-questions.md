# 08 – Questions and answers

## Answered

1. **Store window titles/URLs?** → Details (title, URL, path) for **24 h**, then only app or domain. Only a short,
   sanitized topic stays permanently (`04-privacy.md`).
2. **Sandbox** → off; instead Hardened Runtime, no dependencies, automatic network check and a firewall rule as an
   additional barrier (`09-implementation-plan.md` 1.1).
4. **Backup** → daily, local, without details.
5. **Privacy zones** → password managers and banks automatically; more in Settings. No titles, no screenshots, no AI
   there.
6. **Thresholds** → distraction from **> 60 s**; **> 5 min** of distraction = **break**; **> 3 min** without input =
   **away**, with background work only from **7 min**.
7. **Agent running, nobody typing** → counts as work up to 7 min (see 6).
9. **YouTube** → always a distraction. **Spotify** in the foreground > 60 s → distraction.
12. **Projects** → folder name or Git repo name. **Browser profiles** and Google accounts decide between personal and
    work; **localhost** is always work. Unclear research → work → catch-all project with a question.
13. **Kind of activity** → yes (meeting, preparation, implementation …), mainly for statistics.
14. **Calendar** → may be read, locally only.
19. **Screenshots/OCR** → only when needed, only in memory.
22. **Bundle ID** → stays `com.mohamedbazara.PrivacyTimeTracker`, also under the name Hourlatch. Otherwise permissions and
    settings would be lost; for the same reason the data folders keep their name.

Personal details (profiles, accounts, banks, clients) belong in the app's settings, never in this repo.

## Assumptions

- **The day changes at 03:00**, so that work into the night counts toward the previous day.
- **Away ≥ 20 min** between two work phases = break; locked/asleep ≥ 5 min = break.
- **Personal** is a state of its own: no distraction, no work.
- A Safari profile called “Privat”/“Private” cannot be told apart from a private window and is treated like one to be on
  the safe side. Recommendation: call the profile “Personal”.
- Projects from folders belong to the default work area until they are assigned differently.

## Still open

8. Reading without input (long docs): silently count as away (current behavior), or ask on return?
11. Fixed working hours? (currently: purely automatic detection)
