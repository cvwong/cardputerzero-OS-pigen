#!/bin/bash
# Tests for cz-tasks — the todo.txt task list and one-line notes app behind
# Notes -> Task list / Notepad (main screen key 4).
#
# Three layers, because the app has three kinds of promise to keep:
#   1. the scriptable subcommands, driven as a black box (what a shell script or
#      a test can rely on);
#   2. the storage engine, driven by sourcing the function half of the script —
#      the crash-recovery and stale-save paths cannot be reached any other way,
#      since they depend on state that only exists between a load and a write;
#   3. the rendered screens, measured against the same 53-column / 13-row budget
#      tests/cz-menu-theme-layout.sh enforces on the menus.
#
# Run: bash tests/cz-tasks.sh
set -u
export LC_ALL=C.UTF-8
HERE="$(cd "$(dirname "$0")" && pwd)"
FILES="$HERE/../stage2/06-cpz-features/files"
CZ="$FILES/cz-tasks"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
# ck <description> <needle> <haystack>
ck() {
    case "$3" in *"$2"*) ok "$1" ;;
        *) bad "$1 (wanted '$2', got: $(printf '%s\n' "$3" | head -4 | tr '\n' '|'))" ;;
    esac
}
ckno() {
    case "$3" in *"$2"*) bad "$1 (unexpectedly found '$2')" ;; *) ok "$1" ;; esac
}
# ckeq <description> <want> <got> — exact whole-output comparison, for the cases
# where a substring match would pass on a wrong ordering.
ckeq() {
    if [ "$2" = "$3" ]; then ok "$1"
    else bad "$1
  want: $(printf '%s' "$2" | tr '\n' '|')
  got:  $(printf '%s' "$3" | tr '\n' '|')"
    fi
}

[ -f "$CZ" ] || { bad "cz-tasks not found at $CZ"; exit 1; }
bash -n "$CZ" || { bad "cz-tasks has a shell syntax error"; exit 1; }

WORK=$(mktemp -d)
STUB="$WORK/stub"
LIBF="$WORK/engine.sh"
WIRELESS="$WORK/wireless"
mkdir -p "$STUB"
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------------------
# EVERY test must set CZ_TASKS_DIR. The default is $HOME/tasks and ensure_dir
# creates it on demand, so an unset variable silently writes into the real home
# directory - which is exactly what the first draft of this suite did.
# ---------------------------------------------------------------------------
T="$WORK/tasks"
newtasks() { T="$WORK/tasks-$1"; mkdir -p "$T"; }
cz() { CZ_TASKS_DIR="$T" bash "$CZ" "$@"; }

# Function half of the script: everything above the dispatch. Same technique
# tests/cz-menu-theme-layout.sh uses to render the real menu rather than a
# hand-copied mirror that can drift.
n=$(grep -n '^VIEW_ARG=' "$CZ" | cut -d: -f1)
[ -n "$n" ] || { bad "cannot find the dispatch marker in cz-tasks"; exit 1; }
head -n $(( n - 1 )) "$CZ" > "$LIBF"

# engine <body> — run shell against the sourced engine in $T.
engine() {
    CZ_TASKS_DIR="$T" CZ_ENGINE_BODY="$1" CZ_ENGINE_LIB="$LIBF" bash -c '
        set -u
        source "$CZ_ENGINE_LIB"
        # DIR is fixed when the script is sourced, so CZ_TASKS_DIR has to be in
        # the environment already. Assert it rather than trusting the caller.
        [ "$DIR" = "$CZ_TASKS_DIR" ] || { echo "harness bug: DIR=$DIR"; exit 9; }
        eval "$CZ_ENGINE_BODY"'
}

# A `clear` that prints a marker, so screens drawn by a run of keystrokes can be
# measured one at a time instead of as a single concatenation.
printf '#!/bin/sh\necho "@@SCREEN@@"\n' > "$STUB/clear"
chmod +x "$STUB/clear"
# Pin the header signal bars: -48 dBm is 4 bars. Without this the test reports
# whatever WiFi the host happens to be on, and the title row width varies.
printf '%s\n' \
  'Inter-| sta-|   Quality        |   Discarded packets               | Missed | WE' \
  ' face | tus | link level noise |  nwid  crypt   frag  retry   misc | beacon | 22' \
  ' wlan1: 0000   62.  -48.  -256        0      0      0      0      7        0' > "$WIRELESS"

# screen <keys> <mode> <screen-no> — the nth screen a key sequence draws, with
# colour stripped.
screen() {
    printf '%b' "$1" \
      | CZ_TASKS_DIR="$T" CZ_THEME="$FILES/cz-theme.sh" CZ_SIGNAL="$FILES/cz-signal.sh" \
        CZ_WIRELESS="$WIRELESS" PATH="$STUB:$PATH" bash "$CZ" "$2" 2>&1 \
      | sed -e 's/\x1b\[[0-9;]*m//g' -e 's/@@SCREEN@@/\n@@SCREEN@@/g' \
      | awk -v want="$3" '/^@@SCREEN@@$/ { s++; next } s == want { print }'
}

# check_screen <label> <keys> <mode> <screen-no> — every box row exactly 53
# columns, and the whole screen inside the 13-row budget. The readline prompt
# ("  > ") and pause's "press any key" sit below bbot by design, as they do in
# cz-record and cz-menu-theme's m_hostname, so only box rows are measured.
check_screen() {
    local label="$1" scr w rows=0 bad=0 l
    scr=$(screen "$2" "$3" "$4")
    while IFS= read -r l; do
        case "$l" in ╔*|╠*|╚*|║*) ;; *) continue ;; esac
        w=${#l}
        [ "$w" -ne 53 ] && { bad=1; echo "  !! $label width $w (want 53): [$l]"; }
        rows=$(( rows + 1 ))
    done <<< "$scr"
    if [ "$rows" -lt 6 ]; then bad=1; echo "  !! $label only $rows box rows - render looks empty"; fi
    if [ "$rows" -gt 13 ]; then bad=1; echo "  !! $label is $rows box rows (console=14, tmux~13)"; fi
    if [ "$bad" = 0 ]; then ok "screen: $label (53 cols, $rows rows)"
    else bad "screen: $label"; fi
}

# =============================================================== parsing ====
# The five example lines from TaskZero's README, which define the format.
newtasks parse
cat > "$T/todo.txt" <<'EOF'
(A) Return library books @errands due:2027-01-08
(B) Draft the outline +book @desk
2026-12-05 Pack the field kit @home +radio
Note: Try the quiet table  ref:14
x 2026-12-05 (A) Post the parcel @errands
EOF
: > "$T/done.txt"

out=$(cz list all)
ckeq "completed lines in todo.txt are not listed but are not removed either" \
"1	(A) Return library books @errands due:2027-01-08
2	(B) Draft the outline +book @desk
3	2026-12-05 Pack the field kit @home +radio
4	Note: Try the quiet table  ref:14" "$out"
ck "the double space in a note line survives" "table  ref:14" "$out"
# The archived line must still be on disk, byte for byte: a desktop tool put it
# there and only a desktop tool should move it.
ck "completed line left in todo.txt untouched" \
   "x 2026-12-05 (A) Post the parcel @errands" "$(cat "$T/todo.txt")"

out=$(cz list priority)
ckeq "priority view lists only prioritised tasks" \
"1	(A) Return library books @errands due:2027-01-08
2	(B) Draft the outline +book @desk" "$out"

# A completed line's "(A)" must NOT count as a priority: upstream parses "x " and
# "(A) " as mutually exclusive, so `x 2026-12-05 (A) ...` has no priority.
out=$(engine 'load; parse_line "x 2026-12-05 (A) Post the parcel @errands"
              echo "done=$P_DONE on=$P_DONE_ON pri=[$P_PRI] ctx=[$P_CTX]"')
ckeq "a completed line reports completion, not the priority after the prefix" \
     "done=1 on=2026-12-05 pri=[] ctx=[@errands]" "$out"

out=$(engine 'load; parse_line "(A) Return library books @errands due:2027-01-08"
              echo "pri=$P_PRI due=$P_DUE ctx=$P_CTX prj=$P_PRJ note=$P_NOTE"')
ckeq "priority, due and context parse" "pri=A due=2027-01-08 ctx=@errands prj= note=0" "$out"

out=$(engine 'load; parse_line "(B) Draft the outline +book @desk"
              echo "pri=$P_PRI due=[$P_DUE] ctx=$P_CTX prj=$P_PRJ"')
ckeq "project tag parses" "pri=B due=[] ctx=@desk prj=+book" "$out"

# A creation date stays in the text and its tags still filter.
out=$(engine 'load; parse_line "2026-12-05 Pack the field kit @home +radio"
              echo "ctx=$P_CTX prj=$P_PRJ due=[$P_DUE]"')
ckeq "creation date is text, tags still parse" "ctx=@home prj=+radio due=[]" "$out"

# Unknown extensions carry no behaviour and an "@" or "+" needs a second
# character to be a tag, exactly as upstream's `word.size() > 1` requires.
out=$(engine 'load; parse_line "Note: Try the quiet table  ref:14 @"
              echo "note=$P_NOTE ctx=[$P_CTX] due=[$P_DUE]"')
ckeq "a bare @ is not a tag; Note: makes it a note" "note=1 ctx=[] due=[]" "$out"

out=$(engine 'load; parse_line "due:2026-02-30 broken"
              echo "due=[$P_DUE]"')
ckeq "an impossible date is not a due date (Feb 30)" "due=[]" "$out"
out=$(engine 'load; parse_line "due:2024-02-29 leap" ; echo "due=[$P_DUE]"')
ckeq "2024-02-29 is valid (leap year)" "due=[2024-02-29]" "$out"
out=$(engine 'load; parse_line "due:2026-02-29 common" ; echo "due=[$P_DUE]"')
ckeq "2026-02-29 is invalid (not a leap year)" "due=[]" "$out"
out=$(engine 'load; parse_line "due:2026-12-31 x due:2020-01-01" ; echo "due=[$P_DUE]"')
ckeq "the FIRST valid due: token wins" "due=[2026-12-31]" "$out"

# ============================================ ordering (upstream select()) ==
newtasks order
cat > "$T/todo.txt" <<'EOF'
no priority no due
(Z) lowest priority
due:2020-01-01 undated-vs-dated marker
(A) top priority
(B) mid priority due:2030-01-01
(A) top priority but later due:2031-01-01
EOF
: > "$T/done.txt"
out=$(cz list all | cut -f2-)
# Within one priority a DATED task precedes an undated one, even when the dated
# one is later in the file and its due date is the furthest away - priority first,
# then datedness, then due date, then file order.
ckeq "sort: A before B before Z before none; dated before undated; earlier due first; ties keep file order" \
"(A) top priority but later due:2031-01-01
(A) top priority
(B) mid priority due:2030-01-01
(Z) lowest priority
due:2020-01-01 undated-vs-dated marker
no priority no due" "$out"

newtasks order2
cat > "$T/todo.txt" <<'EOF'
undated task
due:2999-12-31 far future
due:2000-01-01 long past
EOF
: > "$T/done.txt"
out=$(cz list all | cut -f2-)
ckeq "same priority (none): both dated tasks precede the undated one" \
"due:2000-01-01 long past
due:2999-12-31 far future
undated task" "$out"

# More than nine rows. The sort key ends in a ZERO-PADDED row number, and this is
# the only fixture that can tell: with a bare %d, LC_ALL=C sort orders the ties
# 1, 10, 11, 12, 2, 3 ... and file order is silently lost. A nine-row fixture
# cannot see it at all.
newtasks wideorder
: > "$T/todo.txt"; : > "$T/done.txt"
want=""
for i in $(seq 1 12); do
    cz add "task number $i" >/dev/null
    want="${want:+$want
}task number $i"
done
ckeq "with twelve rows, ties still keep file order (the sort key pads row numbers)" \
     "$want" "$(cz list all | cut -f2-)"

# ================================================================ views ====
newtasks views
cat > "$T/todo.txt" <<'EOF'
(A) pay the gas bill @errands @home due:2000-01-01
water the plants @home +garden
read chapter two +book
Note: the back gate sticks @home
EOF
: > "$T/done.txt"
ckeq "context:@home narrows to that tag" "1	(A) pay the gas bill @errands @home due:2000-01-01
2	water the plants @home +garden
3	Note: the back gate sticks @home" "$(cz list 'context:@home')"
ckeq "context:@errands narrows to that tag" "1	(A) pay the gas bill @errands @home due:2000-01-01" "$(cz list 'context:@errands')"
ckeq "project:+book" "1	read chapter two +book" "$(cz list 'project:+book')"
ckeq "notes view lists only Note: lines" "1	Note: the back gate sticks @home" "$(cz list notes)"
ckeq "context (no tag) lists everything carrying a context" "1	(A) pay the gas bill @errands @home due:2000-01-01
2	water the plants @home +garden
3	Note: the back gate sticks @home" "$(cz list context)"
# The Due view includes today and earlier; 2000-01-01 is always in the past.
ckeq "due view includes past-due tasks" "1	(A) pay the gas bill @errands @home due:2000-01-01" "$(cz list due)"
out=$(cz list bogus 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "an unknown view is an error" || bad "an unknown view is an error (rc=$rc)"
ck "the unknown-view error names the view" "bogus" "$out"

out=$(cz tags context)
ckeq "tag counts are per OPEN task, in C sort order" "@errands	1
@home	3" "$out"
out=$(cz tags project); ck "project tag counts" "+book" "$out"; ck "project tag counts (garden)" "+garden" "$out"

out=$(cz stats)
ck "stats counts open" "open	4" "$out"
ck "stats counts notes" "notes	1" "$out"
ck "stats counts late" "late	1" "$out"
ck "stats counts archived" "done	0" "$out"

# =========================================================== mutations ====
newtasks mutate
cz add 'Buy milk @shop' >/dev/null
cz add 'Write report +work' >/dev/null
cz note 'the quiet table' >/dev/null
ckeq "add appends in file order" "1	Buy milk @shop
2	Write report +work
3	Note: the quiet table" "$(cz list)"
ckeq "note prepends the Note: marker" "Note: the quiet table" "$(sed -n 3p "$T/todo.txt")"

# Row numbers below are positions in the SORTED view, so these run while every
# line is still unprioritised and view order equals file order. Adding a
# priority reorders the view - that is covered separately at the end.
out=$(cz pri 1); ckeq "pri: none -> A" "A" "$out"
out=$(cz pri 1); ckeq "pri: A -> B" "B" "$out"
ck "the file really carries the new priority" "(B) Buy milk @shop" "$(cat "$T/todo.txt")"

out=$(cz edit 2 'Write the Q4 report +work due:2030-06-01')
ck "edit reports the new text" "Write the Q4 report +work due:2030-06-01" "$out"
ck "edit rewrote the line" "Write the Q4 report +work due:2030-06-01" "$(cat "$T/todo.txt")"

out=$(cz del 1); ck "del reports what it deleted" "deleted" "$out"
ckno "del removed the line" "Buy milk" "$(cat "$T/todo.txt")"

out=$(cz done 1)
ck "done reports the completed line" "done" "$out"
ckno "done removed it from todo.txt" "Write the Q4 report" "$(cat "$T/todo.txt")"
ck "done archived it with the device date and the x prefix" \
   "x $(date +%Y-%m-%d) Write the Q4 report +work due:2030-06-01" "$(cat "$T/done.txt")"
ck "archive lists it" "Write the Q4 report" "$(cz archive)"
ck "stats sees the archived task" "done	1" "$(cz stats)"

# The marker goes after an existing priority prefix, or the priority is lost.
newtasks noteprefix
cz note 'a plain note' >/dev/null
cz note 'Note: already marked' >/dev/null
cz note '(B) prioritised note' >/dev/null
ckeq "ensure_note prefixes, and never double-prefixes" \
"Note: a plain note
Note: already marked
(B) Note: prioritised note" "$(cat "$T/todo.txt")"
out=$(cz list notes | cut -f2-)
# The notes view uses the same ordering as every other view, so the prioritised
# note leads: keeping its priority is the point of putting "Note:" after "(B)".
ckeq "a prioritised note is still a note, and still parses its priority" \
"(B) Note: prioritised note
Note: a plain note
Note: already marked" "$out"
ckeq "and it keeps its priority in the priority view" "(B) Note: prioritised note" \
     "$(cz list priority | cut -f2-)"

# A line typed with its own "x " prefix goes straight to the archive view: it is
# not an open task, so `list` must not show it.
newtasks xprefix
printf 'x 2026-01-01 already done by hand\nstill open\n' > "$T/todo.txt"; : > "$T/done.txt"
ckeq "a hand-written completed line is not an open task" "1	still open" "$(cz list)"

# ============================================ blank lines and odd bytes ====
newtasks preserve
printf 'first\n\n   \nlast line with  double space\nunknown ~~~ marker\n' > "$T/todo.txt"
: > "$T/done.txt"
before=$(sha256sum < "$T/todo.txt")
cz add 'appended' >/dev/null
after=$(cat "$T/todo.txt")
ck "blank lines stay in the file" "first

" "$after"
ck "a whitespace-only line stays" "   " "$after"
ck "the double space is preserved" "last line with  double space" "$after"
ck "an unrecognised marker stays as plain text" "unknown ~~~ marker" "$after"
ck "the new line went on the end" "appended" "$after"
[ "$before" != "$(sha256sum < "$T/todo.txt")" ] && ok "the file did change (the test is not vacuous)"

# Deleting must not disturb the lines it is not deleting.
newtasks preserve2
printf 'alpha\n\nbeta\n\ngamma\n' > "$T/todo.txt"; : > "$T/done.txt"
# Row 2 of the view is "beta": blank lines are skipped when numbering, but they
# are still lines in the file and must survive.
ckeq "the view numbers only non-blank rows" "1	alpha
2	beta
3	gamma" "$(cz list)"
cz del 2 >/dev/null
ckeq "deleting one line keeps every blank line and the others in order" \
"alpha


gamma" "$(cat "$T/todo.txt")"

# ================================================ line endings and the BOM ==
newtasks endings
printf '\xef\xbb\xbf(B) bom line\r\n\r\nplain lf line\r\nunterminated' > "$T/todo.txt"
: > "$T/done.txt"
cz add 'appended' >/dev/null
out=$(cat -v "$T/todo.txt")
ck "the UTF-8 BOM is re-written" "M-oM-;M-?(B) bom line" "$out"
ck "CRLF lines stay CRLF" "bom line^M" "$out"
ck "a blank CRLF line is preserved" "^M" "$out"
ck "the unterminated last line got a separator before the append" "unterminated^M" "$out"
ck "the appended line uses the file's own ending" "appended^M" "$out"

newtasks endings2
printf 'alpha\nbeta\n' > "$T/todo.txt"; : > "$T/done.txt"
cz add gamma >/dev/null
ckeq "an LF file stays LF" "alpha
beta
gamma" "$(cat "$T/todo.txt")"
ckno "an LF file gained no CR" "^M" "$(cat -v "$T/todo.txt")"

# Completing a task out of a CRLF file must not convert the archive to LF-only
# guesswork: done.txt starts empty, and upstream appends with "the first line
# ending in the destination file, or LF for a new file".
newtasks endings3
printf 'one\r\ntwo\r\n' > "$T/todo.txt"; : > "$T/done.txt"
cz done 1 >/dev/null
ck "the surviving line keeps its CRLF" "two$(printf '\r')" "$(cat "$T/todo.txt")"
ckeq "a brand-new done.txt is written with LF" "x $(date +%Y-%m-%d) one" "$(cat "$T/done.txt")"

# ============================================= error paths must not write ===
newtasks errors
cz add 'one' >/dev/null
cz add 'two' >/dev/null
snapshot=$(sha256sum < "$T/todo.txt")
for args in "done 99" "del 0" "edit 9 x" "pri abc" "done -1" "done 1.5" "tags" "tags bogus"; do
    # shellcheck disable=SC2086
    out=$(cz $args 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then ok "refuses: cz-tasks $args"
    else bad "refuses: cz-tasks $args (rc=0, output: $out)"; fi
done
[ "$snapshot" = "$(sha256sum < "$T/todo.txt")" ] \
    && ok "every refused command left todo.txt byte-identical" \
    || bad "a refused command MODIFIED todo.txt"
ckeq "and the list is still intact" "1	one
2	two" "$(cz list)"

# A blank add is refused: todo.txt lines are the product, and an empty one is
# indistinguishable from the blank lines the format says to preserve.
out=$(cz add '   ' 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "refuses to add a blank line" || bad "refuses to add a blank line (rc=$rc)"

# Die must not be swallowed by a command substitution. `row_index` used to call
# die, whose `exit 1` killed only the subshell, so `done 99` printed an error and
# then completed row 1 anyway.
newtasks subshell
cz add 'the only row' >/dev/null
out=$(cz done 99 2>&1)
ck "the out-of-range error is reported" "only 1 row" "$out"
ck "and the row was NOT completed" "the only row" "$(cat "$T/todo.txt")"
ckno "done.txt is still empty" "x " "$(cat "$T/done.txt")"

# ================================================== engine: stale saves ====
newtasks stale
printf 'Buy milk @shop\nWrite report +work\n' > "$T/todo.txt"; : > "$T/done.txt"
out=$(engine '
    load
    printf "Buy milk @shop\nWrite report +work\nAdded from the desktop\n" > "$TODO"
    if set_line 0 "clobbered by the panel" 2>&1; then echo SUCCEEDED; else echo REFUSED; fi')
ck "a write after an unseen desktop edit is refused" "REFUSED" "$out"
ck "the desktop edit survived" "Added from the desktop" "$(cat "$T/todo.txt")"
ckno "the refused write did not land" "clobbered by the panel" "$(cat "$T/todo.txt")"

# Each probe needs its own directory: the refused write leaves the desktop edit
# in place, and a second probe that rewrites the SAME bytes finds the sha it
# just loaded and legitimately passes - testing nothing. That false green is how
# the first draft of this section missed the completion path entirely.
newtasks stale2
printf 'Buy milk @shop\nWrite report +work\n' > "$T/todo.txt"; : > "$T/done.txt"
out=$(engine '
    load
    printf "edited from the desktop\n" > "$TODO"
    if complete_row 0 2>&1; then echo SUCCEEDED; else echo REFUSED; fi')
ck "completing after an unseen desktop edit is refused too" "REFUSED" "$out"
ck "and that desktop edit survived" "edited from the desktop" "$(cat "$T/todo.txt")"
ckno "the refused completion archived nothing" "x " "$(cat "$T/done.txt")"

newtasks stale3
printf 'Buy milk @shop\nWrite report +work\n' > "$T/todo.txt"; : > "$T/done.txt"
out=$(engine '
    load
    printf "edited from the desktop\n" > "$TODO"
    if cmd_add_raw "appended by the panel" 2>&1; then echo SUCCEEDED; else echo REFUSED; fi')
ck "adding after an unseen desktop edit is refused too" "REFUSED" "$out"
ckno "and the panel append did not land" "appended by the panel" "$(cat "$T/todo.txt")"

newtasks stale4
printf 'Buy milk @shop\nWrite report +work\n' > "$T/todo.txt"; : > "$T/done.txt"
out=$(engine '
    load
    printf "edited from the desktop\n" > "$TODO"
    if delete_row 0 2>&1; then echo SUCCEEDED; else echo REFUSED; fi')
ck "deleting after an unseen desktop edit is refused too" "REFUSED" "$out"
ck "and the desktop edit survived the refused delete" "edited from the desktop" "$(cat "$T/todo.txt")"

# A reload clears the refusal, which is what the on-screen message tells you to
# do, so it has to actually work.
newtasks stale5
printf 'Buy milk @shop\nWrite report +work\n' > "$T/todo.txt"; : > "$T/done.txt"
out=$(engine '
    load
    printf "Buy milk @shop\nWrite report +work\nAdded from the desktop\n" > "$TODO"
    set_line 0 x >/dev/null 2>&1
    load
    if set_line 0 "edited after reload" 2>&1; then echo SUCCEEDED; else echo REFUSED; fi')
ck "after a reload the save is accepted" "SUCCEEDED" "$out"
ck "the reloaded edit kept the desktop line" "Added from the desktop" "$(cat "$T/todo.txt")"
ck "and wrote the panel edit" "edited after reload" "$(cat "$T/todo.txt")"

# ====================================== engine: interrupted-move recovery ===
# The marker is written first, then the archive, then todo.txt, then the marker
# is cleared. Both interruption points must leave exactly one copy of the task.
newtasks recover1
printf 'Buy milk @shop\nWrite report +work\n' > "$T/todo.txt"; : > "$T/done.txt"
printf '%s\n%s\n' 'Buy milk @shop' "x 2026-12-28 Buy milk @shop" > "$T/.cz-tasks-move"
engine 'load; true' >/dev/null
ckno "crash before the archive write: task removed from todo.txt" "Buy milk" "$(cat "$T/todo.txt")"
ck "crash before the archive write: task archived" "x 2026-12-28 Buy milk @shop" "$(cat "$T/done.txt")"
[ -e "$T/.cz-tasks-move" ] && bad "crash before the archive write: marker left behind" \
                          || ok "crash before the archive write: marker cleared"
ck "crash before the archive write: the unrelated line is untouched" "Write report +work" "$(cat "$T/todo.txt")"
count=$(cat "$T/todo.txt" "$T/done.txt" | grep -c 'Buy milk')
[ "$count" = 1 ] && ok "crash before the archive write: exactly one copy (no loss, no duplicate)" \
                 || bad "crash before the archive write: $count copies, want 1"

newtasks recover2
printf 'Buy milk @shop\nWrite report +work\n' > "$T/todo.txt"
printf 'x 2026-12-28 Buy milk @shop\n' > "$T/done.txt"
printf '%s\n%s\n' 'Buy milk @shop' 'x 2026-12-28 Buy milk @shop' > "$T/.cz-tasks-move"
engine 'load; true' >/dev/null
count=$(cat "$T/todo.txt" "$T/done.txt" | grep -c 'Buy milk')
[ "$count" = 1 ] && ok "crash after the archive write: duplicate resolved to one copy" \
                 || bad "crash after the archive write: $count copies, want 1"
ck "crash after the archive write: the unrelated line is untouched" "Write report +work" "$(cat "$T/todo.txt")"
[ -e "$T/.cz-tasks-move" ] && bad "crash after the archive write: marker left behind" \
                          || ok "crash after the archive write: marker cleared"

# A truncated or empty marker must not destroy anything.
newtasks recover3
printf 'Buy milk @shop\n' > "$T/todo.txt"; : > "$T/done.txt"
printf 'Buy milk @shop\n' > "$T/.cz-tasks-move"
engine 'load; true' >/dev/null
ck "a half-written marker is dropped without touching the task" "Buy milk @shop" "$(cat "$T/todo.txt")"
[ -e "$T/.cz-tasks-move" ] && bad "a half-written marker was left behind" \
                          || ok "a half-written marker was cleaned up"

# ======================================================= engine: locking ===
newtasks locking
printf 'a\n' > "$T/todo.txt"; : > "$T/done.txt"
CZ_TASKS_DIR="$T" bash -c '
    set -u; source "'"$LIBF"'"
    load
    if lock_dir; then sleep 2; unlock_dir; fi' &
holder=$!
sleep 0.7
out=$(engine 'load; if lock_dir; then echo SECOND-GOT-LOCK; else echo second-refused; fi')
wait "$holder" 2>/dev/null
ck "flock excludes a second writer while the first holds the directory" "second-refused" "$out"

# No lock FILE may appear in the data directory: it would show up in a desktop
# file listing of a directory the user is told to edit by hand.
newtasks nolockfile
cz add 'x' >/dev/null
cz done 1 >/dev/null
extra=$(cd "$T" && ls -A | grep -v -x -e todo.txt -e done.txt || true)
[ -z "$extra" ] && ok "no scratch files left in the data directory" \
                || bad "leftovers in the data directory: $extra"

# ==================================================== engine: cycle rules ==
newtasks cycle
out=$(engine '
    echo "$(cycle_priority "plain task")"
    echo "$(cycle_priority "(Z) at the end")"
    echo "$(cycle_priority "(A) near the start")"
    echo "$(cycle_priority "x 2026-01-01 completed (A)")"')
ckeq "cycle: none->(A), Z->none, A->B, completed is a no-op" \
"(A) plain task
at the end
(B) near the start
x 2026-01-01 completed (A)" "$out"

out=$(engine '
    echo "$(ensure_note "a plain note")"
    echo "$(ensure_note "Note: already marked")"
    echo "$(ensure_note "(A) prioritised")"
    echo "$(ensure_note "x 2026-01-01 archived note")"')
ckeq "ensure_note prefixes, and never double-prefixes" \
"Note: a plain note
Note: already marked
(A) Note: prioritised
x 2026-01-01 Note: archived note" "$out"

# ================================================================ screens ==
newtasks screens
cz add '(A) Return library books @errands due:2027-01-08' >/dev/null
cz add '(B) Draft the outline +book @desk' >/dev/null
cz add 'Pack the field kit @home +radio' >/dev/null
cz add 'Review library loans due:2000-01-01 @errands' >/dev/null
cz note 'Try the quiet table by the window, ref:14 and a long tail' >/dev/null
for i in 1 2 3 4 5; do cz add "filler task number $i @home" >/dev/null; done
cz done 1 >/dev/null

check_screen "task list, page 1"     'q'    todo  1
check_screen "task list, page 2"     '>q'   todo  2
check_screen "key help"              'hqq'  todo  2
check_screen "add prompt"            'a\nq' todo  2
check_screen "edit prompt"           'e\nq' todo  2
check_screen "delete confirmation"   'xnq'  todo  2
check_screen "done archive"          'dq'   todo  2
check_screen "context picker"        'v0q'  todo  2
check_screen "notepad"               'q'    notes 1
check_screen "priority view"         'fq'   todo  2
check_screen "due view"              'ffq'  todo  3

# Content assertions on the rendered list, not just its geometry.
scr=$(screen 'q' todo 1)
ck   "the list shows the view name and the open count" "ALL" "$scr"
ck   "the list shows the page number" "page 1/2" "$scr"
ck   "the selection marker sits on the first row" "1 >" "$scr"
ck   "an overdue task is labelled LATE" "LATE Review library loans" "$scr"
ck   "a long line shows as much as fits" "quiet table by the window" "$scr"
ckno "and the rest is cut off, not wrapped onto a second row" "long tail" "$scr"
# 51 columns of usable box; the longest row must not have pushed the border out.
ck   "the right border is still on every row" "║" "$scr"
ckno "the completed task is not in the list" "Return library books" "$scr"

scr=$(screen 'q' notes 1)
ck   "the notepad is titled NOTES" "NOTES" "$scr"
ck   "the notepad shows only note lines" "Note: Try the quiet table" "$scr"
ckno "the notepad hides ordinary tasks" "filler task" "$scr"

scr=$(screen 'dq' todo 2)
ck   "the archive is titled DONE" "DONE" "$scr"
ck   "the archive shows the completion date" "x $(date +%Y-%m-%d)" "$scr"

newtasks emptyscreen
scr=$(screen 'q' todo 1)
ck   "an empty list says it is empty" "(empty)" "$scr"
ck   "and says which key adds one" "press a to add one" "$scr"

newtasks emptynotes
scr=$(screen 'q' notes 1)
ck "an empty notepad says so" "(no notes yet)" "$scr"

# ------------------------------------------------------------- exit codes --
newtasks exits
cz add 'one' >/dev/null
printf 'q' | CZ_TASKS_DIR="$T" CZ_THEME="$FILES/cz-theme.sh" CZ_SIGNAL="$FILES/cz-signal.sh" \
    CZ_WIRELESS="$WIRELESS" PATH="$STUB:$PATH" bash "$CZ" todo >/dev/null 2>&1
rc=$?
[ "$rc" = 100 ] && ok "q exits 100 (the menus' clean-quit, no press-any-key)" \
                || bad "q exits 100 (got $rc)"
printf '\033' | CZ_TASKS_DIR="$T" CZ_THEME="$FILES/cz-theme.sh" CZ_SIGNAL="$FILES/cz-signal.sh" \
    CZ_WIRELESS="$WIRELESS" PATH="$STUB:$PATH" bash "$CZ" todo >/dev/null 2>&1
rc=$?
[ "$rc" = 100 ] && ok "ESC exits 100 too" || bad "ESC exits 100 too (got $rc)"
# EOF must not spin: read fails, and the app leaves rather than redrawing forever.
printf '' | CZ_TASKS_DIR="$T" CZ_THEME="$FILES/cz-theme.sh" CZ_SIGNAL="$FILES/cz-signal.sh" \
    CZ_WIRELESS="$WIRELESS" PATH="$STUB:$PATH" timeout 10 bash "$CZ" todo >/dev/null 2>&1
rc=$?
[ "$rc" = 100 ] && ok "EOF exits 100 instead of redrawing forever" \
                || bad "EOF exits 100 instead of redrawing forever (got $rc)"

# A first run into a directory that does not exist yet must create it, empty.
first="$WORK/first-run"
out=$(CZ_TASKS_DIR="$first" bash "$CZ" list 2>&1); rc=$?
[ "$rc" = 0 ] && ok "first run into a missing directory succeeds" || bad "first run into a missing directory succeeds ($out)"
[ -d "$first" ] && ok "the directory was created" || bad "the directory was not created"
[ -f "$first/todo.txt" ] && [ ! -s "$first/todo.txt" ] \
    && ok "todo.txt is created EMPTY - nothing is seeded" \
    || bad "todo.txt should be created empty (no starter lines)"
[ -f "$first/done.txt" ] && ok "done.txt is created" || bad "done.txt is not created"

# ------------------------------------------------------------------ usage --
out=$(cz help)
ck "help documents the interactive modes" "cz-tasks notes" "$out"
ck "help documents the file location" "todo.txt" "$out"
out=$(cz bogus 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "an unknown command is an error" || bad "an unknown command is an error (rc=$rc)"

echo
if [ "$fail" = 0 ]; then echo "TASKS OK"; else echo "TASKS PROBLEM"; exit 1; fi
