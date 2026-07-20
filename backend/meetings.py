#!/usr/bin/env python3
"""Host-side wrapper invoked by the plasmoid.

Runs the compiled meetings-fetch helper inside the "kde-meetings" toolbox
(built by build-toolbox.sh), extracts a Zoom/Teams/Meet/generic join link
from each event's location+description+summary, and prints one JSON object
to stdout describing today's and the upcoming window's meetings.

Usage:
  meetings.py <lookahead_hours>                       poll events + calendars
  meetings.py add --summary S --start ISO --end ISO --calendar ID
              [--location L] [--description D] [--all-day]
  meetings.py modify --uid U [--summary S] [--start ISO] [--end ISO]
              [--location L] [--description D]
  meetings.py delete --uid U

Mutation subcommands pass their arguments straight through to meetings-fetch
and echo its {"ok": ...} JSON result.
"""
import json
import re
import subprocess
import sys
from datetime import datetime, timedelta
from pathlib import Path

REPO_DIR = Path(__file__).resolve().parent.parent
FETCH_BIN = REPO_DIR / "backend" / "meetings-fetch" / "build" / "meetings-fetch"
CONTAINER = "kde-meetings"

LINK_PATTERNS = [
    ("zoom", re.compile(r"https?://[\w.-]*zoom\.us/\S+", re.IGNORECASE)),
    ("teams", re.compile(r"https?://[\w.-]*teams\.microsoft\.com/\S+", re.IGNORECASE)),
    ("meet", re.compile(r"https?://meet\.google\.com/\S+", re.IGNORECASE)),
]
GENERIC_LINK_NEAR_KEYWORD = re.compile(
    r"(?:join|meeting|call)[^\n]{0,60}?(https?://\S+)|(https?://\S+)[^\n]{0,60}?(?:join|meeting|call)",
    re.IGNORECASE,
)


def clean_url(url: str) -> str:
    return url.rstrip('">).,\'')


def find_join_link(*texts: str):
    haystack = "\n".join(t for t in texts if t)
    for provider, pattern in LINK_PATTERNS:
        m = pattern.search(haystack)
        if m:
            return provider, clean_url(m.group(0))
    m = GENERIC_LINK_NEAR_KEYWORD.search(haystack)
    if m:
        url = m.group(1) or m.group(2)
        return "generic", clean_url(url)
    return None, None


def parse_when(value: str) -> datetime:
    dt = datetime.fromisoformat(value)
    if dt.tzinfo is None:
        # Floating-time events serialize without an offset; interpret them in
        # local time so they stay comparable with the aware "now".
        dt = dt.astimezone()
    return dt


def run_fetch(args: list) -> dict | None:
    result = subprocess.run(
        ["toolbox", "run", "--container", CONTAINER, str(FETCH_BIN), *args],
        capture_output=True, text=True, timeout=60,
    )
    if not result.stdout.strip():
        print(f"meetings-fetch failed (rc={result.returncode}): {result.stderr.strip()[-500:]}", file=sys.stderr)
        return None
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as e:
        print(f"meetings-fetch produced non-JSON output: {e}", file=sys.stderr)
        return None


def mutate(args: list) -> int:
    """Pass an add/modify/delete command through and echo the JSON result."""
    result = run_fetch(args)
    if result is None:
        print(json.dumps({"ok": False, "error": "backend produced no output"}))
        return 1
    print(json.dumps(result))
    return 0 if result.get("ok") else 1


def main():
    if len(sys.argv) > 1 and sys.argv[1] in ("add", "modify", "delete"):
        sys.exit(mutate([f"--{sys.argv[1]}", *sys.argv[2:]]))

    lookahead_hours = int(sys.argv[1]) if len(sys.argv) > 1 else 24
    now = datetime.now().astimezone()
    window_end = now + timedelta(hours=lookahead_hours)

    from_date = now.date().isoformat()
    to_date = window_end.date().isoformat()

    fetched = run_fetch(["--from", from_date, "--to", to_date]) or {}
    raw_events = fetched.get("events", [])
    calendars = fetched.get("calendars", [])

    events = []
    for ev in raw_events:
        start = parse_when(ev["start"])
        end = parse_when(ev["end"])
        all_day = ev.get("allDay", False)
        # KCalendarCore all-day dtEnd is 00:00 of the *inclusive* last day;
        # the event is ongoing until the end of that day.
        effective_end = end + timedelta(days=1) if all_day else end
        if effective_end < now or start > window_end:
            continue
        provider, join_url = find_join_link(
            ev.get("location", ""),
            ev.get("url", ""),
            ev.get("customText", ""),
            ev.get("description", ""),
            ev.get("summary", ""),
        )
        events.append({
            "uid": ev["uid"],
            "title": ev.get("summary", ""),
            "location": ev.get("location", ""),
            "description": ev.get("description", ""),
            "start": start.isoformat(),
            "end": end.isoformat(),
            "allDay": all_day,
            "isToday": start.date() == now.date() or (start <= now <= effective_end),
            "minutesUntilStart": (start - now).total_seconds() / 60,
            "joinUrl": join_url,
            "provider": provider,
        })

    print(json.dumps({
        "generatedAt": now.isoformat(),
        "lookaheadHours": lookahead_hours,
        "events": events,
        "calendars": calendars,
    }))


if __name__ == "__main__":
    main()
