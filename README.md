<img src="docs/screenshots/app-icon.png" width="96" alt="Hourlatch app icon">

# Hourlatch

**Your time, measured on your Mac. And it stays there.**

Hourlatch is a time tracker for macOS that runs entirely on your Mac. It recognizes what you are working on, files the
time under areas, projects and activities, and shows work, breaks, distractions and leisure honestly. No account, no
cloud, no networking code – every build checks that.

Requires macOS 27 and Apple Silicon. Inspired by [rize.io](https://rize.io).

## Preview (demo data)

| Today | Menu bar |
|---|---|
| <img src="docs/screenshots/today.png" width="520" alt="Today"> | <img src="docs/screenshots/menubar.png" width="260" alt="Menu bar panel"> |

| Week | Train |
|---|---|
| <img src="docs/screenshots/week.png" width="360" alt="Week"> | <img src="docs/screenshots/train.png" width="420" alt="Train"> |

Recreate the screenshots (uses its own demo database, never touches your real data):

```bash
scripts/snapshots.sh
```

## Build and run

1. Open `Hourlatch.xcodeproj` in Xcode and choose your own team under *Signing & Capabilities*. A free Apple ID is
   enough. With a stable signature macOS keeps the permissions you grant between builds.
2. Run the `Hourlatch` scheme.
3. Grant Accessibility access. All other permissions are optional and explained in Settings → Permissions.

Run the tests:

```bash
cd TrackerKit && swift test
```

## Structure

| Folder | Content |
|---|---|
| `Hourlatch/` | App (menu bar, tracking engine, user interface) |
| `TrackerKit/` | Swift package with all core modules, testable with `swift test` |
| `Config/` | Entitlements (Hardened Runtime, no sandbox, no network) |
| `scripts/privacy-check.sh` | Build step: fails if the program contains networking functions |
| `scripts/test-module.sh` | Tests a single module in isolation |
| `scripts/make-app-icon.swift` | Draws the app icon and the menu bar symbols |

## Documentation

| File | Content |
|---|---|
| [docs/01-vision.md](docs/01-vision.md) | Goals, principles, non-goals |
| [docs/02-requirements.md](docs/02-requirements.md) | Features with priorities (MVP / V2) |
| [docs/03-architecture.md](docs/03-architecture.md) | Modules, data flow, data model, resources |
| [docs/04-privacy.md](docs/04-privacy.md) | How the app makes sure nothing leaves the Mac |
| [docs/05-time-model.md](docs/05-time-model.md) | Rules for work, breaks, distractions and leisure |
| [docs/06-categories.md](docs/06-categories.md) | Areas, activities, apps, projects |
| [docs/07-roadmap.md](docs/07-roadmap.md) | Implementation phases |
| [docs/08-open-questions.md](docs/08-open-questions.md) | Questions and decisions |
| [docs/09-implementation-plan.md](docs/09-implementation-plan.md) | Binding plan, rules, permissions |
| [docs/10-design.md](docs/10-design.md) | Design: colors, icon, structure of the interface |
| [docs/11-areas.md](docs/11-areas.md) | Areas, projects, activities and training |

## License

Hourlatch is **source-available**, not open source. The code is licensed under the
[PolyForm Shield License 1.0.0](LICENSE.md): you may read it, build it, change it and use it for free, including at
work. You may not use it to provide a product that competes with Hourlatch.

Copyright and required notices are in [NOTICE.md](NOTICE.md). The name “Hourlatch”, the logo and the author's name are not licensed, see [TRADEMARKS.md](TRADEMARKS.md).
For anything else, ask for a separate license.
