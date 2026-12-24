# 01 – Vision

## What is it about?

A personal, **completely local** time tracker for macOS (Apple Silicon). The model for handling and automatic
categorization is **rize.io**. The app stays small on purpose: it does not have to cover every special case.

## The two main reasons

### 1. Make project effort visible
Even without billing by the hour it is useful to know how much time really goes into a project or client, over its whole
life cycle:

- handling the first inquiry
- every meeting (duration)
- meeting preparation and follow-up
- the actual implementation
- everything that happens on the Mac

**Result:** an overview per client/project, e.g. “Project X: 23 h 40 min, of which 4 h meetings, 2 h preparation …”

### 2. An honest look at your own productivity
- When did the workday really start, and when did it end?
- How many breaks, how many distractions, how often?
- What is real productivity, and what only looks like it (app open, but nothing happens)?
- When is it leisure (after work) rather than a break or a distraction?

**Result:** a day timeline, charts and a **CSV export** for your own analysis.

## Principles (not negotiable)

1. **Nothing leaves the Mac.** No cloud, no telemetry, no sync, no external AI APIs.
2. **Raw data is volatile.** Screen content and OCR text are read only to categorize and then discarded. Window titles
   are kept for 24 hours at most. Only the result is stored for good.
3. **Frugal.** App itself < 200 MB of RAM, low CPU load in the background.
4. **It learns.** Corrections flow into future categorization.
5. **Own app, own code.** It stays possible to understand and control what happens.

## Non-goals

- No team features, no invoicing
- No special treatment for every app (video editing etc.)
- No iOS/iPad version (for now)
