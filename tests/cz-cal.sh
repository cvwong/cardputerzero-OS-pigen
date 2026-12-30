#!/bin/bash
# Tests for cz-cal — the Calendar app behind main-screen key 5.
#
# Three things are pinned, because each fails differently:
#   1. the .ics reader — folded lines, escaped text, DTSTART with and without a
#      time, and malformed files being skipped rather than aborting the app;
#   2. the date arithmetic behind the keys — month stepping must clamp (Jan 31
#      + 1 month is Feb 28, not an exception) and weeks/days must not drift;
#   3. the layout — rendered on a fake screen at the panel's 53x14 and the 36x12
#      minimum, with every write bounds-checked, so an overflowing cell fails
#      here instead of cropping on the device.
#
# The app is loaded by exec'ing the real file, not a copy, so the test cannot
# drift from what ships. Stdlib only, as the app itself is.
# Run: bash tests/cz-cal.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
APP="$REPO/stage2/06-cpz-features/files/cz-cal"
INSTALL="$REPO/stage2/06-cpz-features/01-run.sh"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

[ -f "$APP" ] || { bad "missing $APP"; exit 1; }
head -1 "$APP" | grep -q '^#!/usr/bin/env python3' \
    && ok "cz-cal has a python3 shebang" || bad "shebang"
bash -n "$INSTALL" 2>/dev/null && ok "01-run.sh parses" || bad "01-run.sh does not parse"
grep -qF 'files/cz-cal "${ROOTFS_DIR}/usr/local/bin/cz-cal"' "$INSTALL" \
    && ok "cz-cal is installed to /usr/local/bin" \
    || bad "01-run.sh does not install cz-cal"

# Must stay stdlib-only: this board's Python 3.13 hits a regex/OOM trap on a
# 512 MB device, which is why cz-pocket avoids `re` too.
if grep -nE '^(import|from) (PIL|re|logging|picamera2|requests)' "$APP"; then
    bad "cz-cal imports a forbidden module (PIL/re/logging/picamera2/requests)"
else
    ok "cz-cal imports no PIL/re/logging/picamera2/requests"
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/calendar"

# A file exercising the parts of RFC 5545 this reader must handle, including a
# folded SUMMARY (a leading space continues the previous line).
{
    printf 'BEGIN:VCALENDAR\n'
    printf 'BEGIN:VEVENT\nDTSTART;VALUE=DATE:20261230\nSUMMARY:Standup\nEND:VEVENT\n'
    printf 'BEGIN:VEVENT\nDTSTART:20261230T140000\nSUMMARY:Lunch with\\, team\nEND:VEVENT\n'
    printf 'BEGIN:VEVENT\nDTSTART:20261231T090000\nSUMMARY:A very long title that\n'
    printf '  wraps onto a second line\nEND:VEVENT\n'
    printf 'END:VCALENDAR\n'
} > "$WORK/calendar/a.ics"
printf 'not an ics at all\n' > "$WORK/calendar/junk.ics"
printf 'BEGIN:VEVENT\nSUMMARY:no date\nEND:VEVENT\n' > "$WORK/calendar/undated.ics"

# all-day event in a second file, to prove every file in the folder is read
printf 'BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART:20261230\nSUMMARY:Holiday\nEND:VEVENT\nEND:VCALENDAR\n' \
    > "$WORK/calendar/b.ics"

out=$(HOME="$WORK" CAL_DIR="$WORK/calendar" python3 - "$APP" <<'PY' 2>&1
import datetime as dt, sys, os

src_path = sys.argv[1]
ns = {"__name__": "czcal_test"}
exec(compile(open(src_path).read(), src_path, "exec"), ns)

ev = ns["read_events"](os.environ["CAL_DIR"])
keys = sorted(ev)
print("KEYS:", " ".join(keys))
days = ev.get("2026-12-30", [])
print("TIMES:", "|".join((e.get("time") or "-") + "=" + e.get("summary", "") for e in days))
print("SUMMARY_WRAP:", [e["summary"] for e in ev.get("2026-12-31", [])])
print("UNDATED_IGNORED:", "undated" not in " ".join(keys))

cal = ns["Cal"](ev, today=dt.date(2026, 12, 30))
print("TODAY_EVENTS:", len(cal.events_for(cal.selected)))
cal.shift(months=1)
print("PLUS_MONTH:", cal.selected.isoformat())
cal.selected = dt.date(2026, 1, 31)
cal.shift(months=1)
print("CLAMP:", cal.selected.isoformat())
cal.selected = dt.date(2026, 12, 31)
cal.shift(months=1)
print("YEAR_ROLL:", cal.selected.isoformat())
cal.selected = dt.date(2026, 12, 30)
cal.shift(weeks=-1, days=1)
print("WEEK_MINUS_DAY:", cal.selected.isoformat())
cal.selected = dt.date(2026, 5, 15)
cal.shift(months=-13)
print("MINUS_13_MONTHS:", cal.selected.isoformat())
print("VIEW_KEYS:", [ns["apply"](cal, k) for k in ("h", "l", "j", "k", "t")])
print("QUIT_KEYS:", [ns["apply"](cal, k) for k in ("ESC", "q")])

# Geometry: a fake screen that raises on any out-of-bounds or over-long write.
class Fake:
    def __init__(self, rows, cols):
        self.rows, self.cols = rows, cols
        self.cells = {}
    def getmaxyx(self): return self.rows, self.cols
    def erase(self): self.cells.clear()
    def refresh(self): pass
    def addstr(self, y, x, text, attr=0):
        import curses
        if y < 0 or y >= self.rows or x < 0:
            raise curses.error("out of bounds")
        if x + len(text) > self.cols:
            raise curses.error("line too long")
        for i, ch in enumerate(text):
            self.cells[(y, x + i)] = ch

for (rows, cols) in ((14, 53), (12, 36)):
    screen = Fake(rows, cols)
    try:
        ns["render"](screen, ns["Cal"](ev, today=dt.date(2026, 12, 30)))
    except Exception as exc:
        print("RENDER %dx%d: FAIL %s: %s" % (rows, cols, type(exc).__name__, exc))
        continue
    print("RENDER %dx%d: OK" % (rows, cols))
PY
)

ck() { case "$out" in *"$1"*) ok "$2" ;; *) bad "$2 (missing '$1' in output: $out)";; esac; }

ck "KEYS: 2026-12-30 2026-12-31" "both files in the folder are read"
ck "TIMES: 14:00=Lunch with, team|-=Holiday|-=Standup" "timed and all-day events, escaped comma decoded, sorted by time"
ck "SUMMARY_WRAP: ['A very long title that wraps onto a second line']" "a folded (continuation-space) SUMMARY is joined"
ck "UNDATED_IGNORED: True" "a VEVENT with no DTSTART is ignored"
ck "TODAY_EVENTS: 3" "the selected day's events are returned"
ck "PLUS_MONTH: 2027-01-30" "one month forward"
ck "CLAMP: 2026-02-28" "Jan 31 + 1 month clamps, it does not raise"
ck "YEAR_ROLL: 2027-01-31" "December steps into the next year"
ck "WEEK_MINUS_DAY: 2026-12-24" "week and day steps combine correctly"
ck "MINUS_13_MONTHS: 2025-04-15" "stepping back over a year"
ck "QUIT_KEYS: [True, True]" "ESC and q quit"
ck "RENDER 14x53: OK" "renders on the panel's 53x14 with no cell overflow"
ck "RENDER 12x36: OK" "renders at the 36x12 minimum with no cell overflow"
case "$out" in
    *"RENDER 14x53: FAIL"*|*"RENDER 12x36: FAIL"*) ;;
    *) ok "no render failures reported" ;;
esac

echo
if [ "$fail" = 0 ]; then echo "CZ-CAL OK"; else echo "CZ-CAL PROBLEM"; exit 1; fi
