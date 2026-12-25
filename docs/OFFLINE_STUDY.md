# Offline study materials

FOCUS LOCK works without internet. Enforcement, timers, schedules, logs and
the curiosity inbox are local. Only online pages need a network connection.

## What works offline

- Starting, running and completing strict sessions; the timer and restart
  recovery.
- Blocking and allowing by website rule (unreachable sites simply fail to
  load; the allowance still applies).
- Opening local study materials (PDFs, notes, downloaded lecture videos) with
  a local application that the profile allows.
- Capturing ideas, logs, exports and health checks (a missing extension is
  reported as unavailable, never as healthy).

## What needs internet

- Allowed lecture pages and streaming URLs.
- The DNS proxy's upstream lookups for allowed names (blocked names are
  answered with NXDOMAIN locally and need no internet).
- System updates and downloading a new FOCUS LOCK build (updates are manual;
  see [UPDATES.md](UPDATES.md)).

## Set up a profile for offline study

The study environment is part of a profile. In the app: **Profiles** →
**Edit…** (or **New profile…**) → **Study environment (optional)**. Enable
the launcher, then add application bundle identifiers, local file paths and
lecture URLs. Save the profile. The daemon refuses profile changes during an
active strict session.

You can also create the profile and application rules with the
command-line client (on macOS the database is owned by root):

```sh
CLI=.build/release/focuslock-cli
DB="/Library/Application Support/FocusLock/focuslock.sqlite"

# Create the profile, allow the applications that open local materials,
# and enforce the application allowlist during sessions.
sudo "$CLI" --db "$DB" profile create "Offline Chemistry" --app-control
sudo "$CLI" --db "$DB" profile list          # copy PROFILE_ID
sudo "$CLI" --db "$DB" app add PROFILE_ID com.apple.Preview --name "Preview" --action allow
sudo "$CLI" --db "$DB" app add PROFILE_ID com.apple.Safari --name "Safari" --action allow
```

Then set the study environment fields in the app's profile editor (or through
the core API `FocusLockService.saveProfile`). Add only local paths that exist
on this Mac.

## Open the study environment

In the app: **Sessions** → **Open study environment** next to a profile.
The daemon computes the plan from the active strict session's frozen policy
(or from the profile when no session runs) and returns only items that are
allowed:

- Allowed applications are opened with `NSWorkspace`.
- Local files that exist are opened.
- Lecture URLs whose host the website rules allow are opened.
- Anything prohibited, missing on disk, or not installed is listed in the
  message and **never opened**.

The CLI gives the same plan without opening anything:
`sudo "$CLI" --db "$DB" study-plan PROFILE_ID`.

## A practical offline routine

1. Download the lecture PDFs, slides and videos while internet is allowed.
2. Before the session, turn off Wi-Fi if you want to work fully offline. The
   session timer and restrictions do not depend on the network.
3. Start the strict session, then open the study environment.
4. When you feel the urge to look something up, use the capture bar or press
   ⌥⌘I (while FOCUS LOCK is running). The idea is saved locally for after the
   session.
5. After the deadline, review the curiosity inbox and the dependency
   suggestions.

## Limits to keep in mind

- Only local files open offline. A lecture URL needs internet, and the product
  says so before you start.
- An application that is not allowed by the profile is not opened, even if it
  is listed in the study environment.
- Local file paths are not checked for containment; the daemon checks that the
  path exists, and the plan is yours to write.
