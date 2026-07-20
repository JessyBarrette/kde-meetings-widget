# KDE Meetings

A Plasma 6 widget that lists today's calendar meetings (plus a configurable
24-48h lookahead), shows event details, and gives a one-click "Join" button
for the Zoom / Teams / Google Meet link found in the event. It also raises a
desktop notification a configurable number of minutes before a meeting
starts, and lets you add, edit and delete events in your writable calendars
straight from the popup (the "+" button, and the per-event edit/delete
buttons — deleting asks for a second click to confirm).

Note: editing or deleting a recurring event applies to the whole series, not
a single occurrence; the edit/delete tooltips remind you when that's the
case.

Reads events from whatever Akonadi already has synced (KOrganizer, Google
Calendar resource, Exchange/EWS, CalDAV, ...), so there's no separate
OAuth/credentials to manage.

## Requirements

- A working Akonadi setup with at least one calendar resource configured
  (System Settings → Personal Information → check whatever's synced into
  KOrganizer).
- `toolbox` (present by default on Fedora Aurora/Kinoite/Silverblue).
- [`uv`](https://docs.astral.sh/uv/) for the Python backend.

## How it works

- `backend/meetings-fetch/` is a small C++ tool (built with KF6/KCalendarCore
  + Akonadi) that does a single ranged, recurrence-aware query for events
  between two dates and prints them (plus your calendar list) as JSON —
  including recurring events correctly expanded to their actual occurrence in
  that range. It also has `--add`, `--modify --uid` and `--delete --uid`
  modes that write through Akonadi's IncidenceChanger, so changes sync back
  to the source calendar (Google, CalDAV, ...) like any KOrganizer edit.
- `backend/build-toolbox.sh` creates a Fedora `toolbox` container named
  `kde-meetings`, installs the KF6/Akonadi `-devel` packages, and builds
  `meetings-fetch` inside it. This is needed because on an immutable/atomic
  Fedora (Aurora, Silverblue, Kinoite, ...) there's no writable place to
  `dnf install` build dependencies on the host. The container shares your
  `$HOME` and session D-Bus socket with the host, so the binary running
  inside it talks to your real, already-running Akonadi server — no host
  image changes needed.
- `backend/meetings.py` (runs on the host via `uv run`) invokes
  `meetings-fetch` through `toolbox run`, extracts a meeting-join URL from
  each event's location/description/summary (Zoom, Teams, Google Meet, or a
  generic `https://` link near "join"/"meeting"), and prints JSON describing
  today's and the upcoming window's meetings. It also exposes the mutation
  modes as subcommands (`meetings.py add|modify|delete ...`), usable from
  the CLI too.
- `package/` is the actual Plasma applet: it polls `meetings.py` on a timer,
  renders today's agenda plus the upcoming window, and fires a notification
  once per meeting as it crosses the configured warning threshold.

Note on `konsolekalendar`: KDE ships a CLI (`KDE/akonadi-calendar-tools`)
that looks like it should do this job, but its date-ranged/`--show-next`
query path returned empty results in testing here even when `--all` and
`--next` proved the same events were reachable — a bug in that tool's own
per-day loop, not an Akonadi issue. `meetings-fetch` calls
`KCalendarCore::Calendar::events(start, end, ...)` directly instead, which
sidesteps it.

## Install

```sh
./install.sh
```

Then add the widget to a panel: right-click the panel → Add Widgets →
search "Meetings".

Configure it (lookahead hours, warning lead time, poll interval) via the
widget's own settings: right-click it → Configure Meetings...

## Uninstall

```sh
./uninstall.sh
```

This removes the plasmoid but leaves the `kde-meetings` toolbox container in
place; remove it yourself with `toolbox rm kde-meetings` if you want it gone
too.
# kde-meetings-widget
