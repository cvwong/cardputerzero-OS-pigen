#!/bin/bash
# Unit test for cz-calc: the expression calculator menu entry (key 6 ->
# System -> Calculator). Pipes expressions into the real script and checks
# results, error recovery, ans chaining, the clean-quit status, and that the
# AST guard refuses to execute Python rather than merely erroring on it.
#
# Run: bash tests/cz-calc.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CALC="$HERE/../stage2/06-cpz-features/files/cz-calc"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
# ck <description> <needle> <haystack>
ck() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (wanted '$2', got: $(head -3 <<<"$3" | tr '\n' '|'))" ;; esac; }
ckno() { case "$3" in *"$2"*) bad "$1 (unexpectedly found '$2')" ;; *) ok "$1" ;; esac; }

[ -f "$CALC" ] || { bad "cz-calc not found at $CALC"; exit 1; }

# run <lines...> -> stdout in $out, status in $rc. A trailing q is appended by
# the caller where a clean quit is part of the case; EOF-only cases omit it.
run() { out=$(printf '%s\n' "$@" | "$CALC" 2>&1); rc=$?; }

# ------------------------------------------------------------ arithmetic ----
run '2+3*4' q
ck "precedence: 2+3*4 = 14" "14" "$out"
[ "$rc" = 100 ] && ok "q exits 100 (clean quit, no pause)" || bad "q exits 100 (got $rc)"

run '(1+2)*3.5' q
ck "parentheses and decimals: (1+2)*3.5 = 10.5" "10.5" "$out"

run '7/2' q
ck "true division: 7/2 = 3.5" "3.5" "$out"

run '4/2' q
# With piped stdin the result shares the prompt's line ("> 2"), so strip the
# prompt before demanding an exact line.
if printf '%s\n' "$out" | sed 's/^> //' | grep -qx '2'; then ok "integer-valued float shows as 2, not 2.0"
else bad "integer-valued float shows as 2 (got: $(head -4 <<<"$out" | tr '\n' '|'))"; fi

run '2**10' '7//2' '7%3' q
ck "power: 2**10 = 1024" "1024" "$out"
ck "floor division: 7//2 = 3" "3" "$out"
ck "modulo: 7%3 = 1" "1" "$out"

run '-5+3' q
ck "unary minus: -5+3 = -2" "-2" "$out"

# ------------------------------------------------------------------- ans ----
run '5' 'ans*2' q
ck "ans chains: 5 then ans*2 = 10" "10" "$out"

run 'ans+7' q
ck "ans starts at 0: ans+7 = 7" "7" "$out"

# --------------------------------------------------------- error recovery ---
run '1/0' '2+2' q
ck "division by zero reports an error" "error" "$out"
ck "REPL survives the error: 2+2 = 4" "4" "$out"
[ "$rc" = 100 ] && ok "error path still quits clean" || bad "error path still quits clean (got $rc)"

run '2+' '3*3' q
ck "syntax error reports an error" "error" "$out"
ck "REPL survives a syntax error: 3*3 = 9" "9" "$out"

run 'foo' q
ck "unknown name is an error, not a crash" "error" "$out"

# ------------------------------------------------------------- the guard ----
# The point of the AST walk: these must be REFUSED, and the refusal must not
# have executed anything. The marker file is the proof, not the error text.
run "__import__('os').system('touch $WORK/pwned')" q
ck "call expression refused" "error" "$out"
[ ! -e "$WORK/pwned" ] && ok "injection did not execute (no marker file)" || bad "injection EXECUTED (marker file exists)"

run "open('$WORK/leak', 'w').write('x')" q
ck "open() refused" "error" "$out"
[ ! -e "$WORK/leak" ] && ok "open() did not execute (no file)" || bad "open() EXECUTED (file exists)"

run '().__class__' q
ck "attribute access refused" "error" "$out"

run 'True' q
ckno "bool is not a number" "True" "$(printf '%s\n' "$out" | grep -v error)"

# --------------------------------------------------------------- limits -----
run '9**99999' q
ck "absurd exponent refused instead of hanging" "error" "$out"

run '1e308*10' q
ck "overflow reports out of range" "error" "$out"

# ----------------------------------------------------------- exit paths -----
printf '2+2\n' | "$CALC" >/dev/null 2>&1; rc=$?
[ "$rc" = 100 ] && ok "EOF exits 100" || bad "EOF exits 100 (got $rc)"

run 'EXIT'
[ "$rc" = 100 ] && ok "EXIT (any case) quits" || bad "EXIT (any case) quits (got $rc)"

# ------------------------------------------------------------- banner -------
run q
w=$(printf '%s\n' "$out" | head -2 | awk '{ if (length($0) > m) m = length($0) } END { print m }')
[ "$w" -le 53 ] && ok "banner fits 53 columns (widest $w)" || bad "banner fits 53 columns (widest $w)"

# ------------------------------------------------------------ the keypad ----
# press() is the whole keypad state machine, so the behaviour is asserted
# without a terminal. draw() is driven through a bounds-checking fake screen at
# 53x14, which is the panel: a row that would overflow fails here.
python3 - "$CALC" <<'PY' > "$WORK/keypad.out" 2>&1
import curses, sys

calc_path = sys.argv[1]
ns = {"__name__": "czcalc"}
exec(compile(open(calc_path).read(), calc_path, "exec"), ns)


def typed(keys):
    """Feed keys to a fresh calculator, returning its state at the end."""
    st = ns["new_state"]()
    for k in keys:
        ns["press"](st, k)
    return st


st = typed(["1", "+", "1", "="])
print("SUM", repr(ns["shown"](st)))

# '=' on an empty expression must do nothing at all, not show "=0".
st = ns["new_state"]()
ns["press"](st, "=")
print("EMPTY_EQ", repr(ns["shown"](st)), st["result"])

# Backspace removes the last character of the sum.
st = typed(["1", "2", "3", "BACKSPACE"])
print("BACKSPACE", repr(st["expr"]))

# 'c' clears everything, including a result on screen.
st = typed(["9", "*", "9", "=", "c"])
print("CLEAR", repr(st["expr"]), st["result"])

# A digit after a result starts a new sum; an operator continues from it.
st = typed(["2", "+", "3", "=", "7"])
print("DIGIT_AFTER_RESULT", repr(st["expr"]), st["result"])
st = typed(["2", "+", "3", "=", "*", "2", "="])
print("OP_AFTER_RESULT", repr(ns["shown"](st)))

# Backspace on a result clears the sum rather than editing the result text.
st = typed(["8", "=", "BACKSPACE"])
print("BACKSPACE_ON_RESULT", repr(st["expr"]), st["result"])

# The grid's x and ÷ keys are the evaluator's * and /.
st = typed(["6", "*", "7", "="])
print("TIMES", repr(ns["shown"](st)))
st = typed(["8", "/", "2", "="])
print("DIVIDE", repr(ns["shown"](st)))

# A trailing operator is replaced, not appended: 5 + then * must read "5*".
st = typed(["5", "+", "*"])
print("REPLACE_OP", repr(st["expr"]))

# A leading minus is a negative number, and no other operator may lead.
st = typed(["-", "4"])
print("LEADING_MINUS", repr(st["expr"]))
st = typed(["*", "4"])
print("LEADING_STAR", repr(st["expr"]))

# One decimal point per number, and a bare "." becomes "0.".
st = typed([".", "5"])
print("LEADING_DOT", repr(st["expr"]))
st = typed(["1", ".", "5", "."])
print("ONE_DOT", repr(st["expr"]))
st = typed(["1", ".", "5", "+", "."])
print("DOT_AFTER_OP", repr(st["expr"]))

# A division by zero shows an error, and Backspace clears it.
st = typed(["1", "/", "0", "="])
print("DIV_ZERO", st["error"] != "")
ns["press"](st, "BACKSPACE")
print("ERR_BACKSPACE", repr(st["error"]))

# The sum cannot grow past the panel row: it is capped rather than clipped, so
# the screen never shows a truncated version of what "=" would evaluate.
st = typed(list("1" * 60))
print("EXPR_CAP", len(st["expr"]), len(ns["shown"](st)))
st = typed(list("1" * ns["EXPR_MAX"]))
ns["press"](st, "2")
print("EXPR_CAP_HOLDS", len(st["expr"]) == ns["EXPR_MAX"])
ns["press"](st, "BACKSPACE")
ns["press"](st, "2")
print("EXPR_CAP_AFTER_DEL", len(st["expr"]) == ns["EXPR_MAX"])
st = typed(list("1" * (ns["EXPR_MAX"] - 1)))
ns["press"](st, ".")
print("DOT_AT_CAP", len(st["expr"]) <= ns["EXPR_MAX"])
st = typed(list("9" * (ns["EXPR_MAX"] - 1)) + ["/", "0", "="])
print("ERROR_LEN", len(ns["shown"](st)), repr(st["error"]) != "")

# q and ESC both ask the caller to exit.
st = ns["new_state"]()
print("Q_EXITS", ns["press"](st, "q") is False, ns["press"](st, "ESC") is False)

# ---- layout ------------------------------------------------------------
geo = ns["layout"](14, 53)
print("GRID_W", ns["GRID_W"])
print("GRID_LEFT", geo["grid_left"])
# The keypad is one centred rectangle: its right edge is where the two top
# buttons end, so the columns line up.
print("ALIGNED", geo["top_btns_x"] + len(ns["TOP_BTNS"]) == geo["grid_left"] + ns["GRID_W"])


class Fake:
    def __init__(self, rows, cols):
        self.rows, self.cols, self.cells = rows, cols, {}
        self.attrs = {}

    def getmaxyx(self):
        return self.rows, self.cols

    def erase(self):
        self.cells.clear()

    def refresh(self):
        pass

    def addstr(self, y, x, text, attr=0):
        if y < 0 or y >= self.rows or x < 0:
            raise curses.error("out of bounds")
        if x + len(text) > self.cols:
            raise curses.error("line too long")
        for i, ch in enumerate(text):
            self.cells[(y, x + i)] = ch
            self.attrs[(y, x + i)] = attr


LAST = {}


def render(state, rows=14, cols=53):
    scr = Fake(rows, cols)
    ns["draw"](scr, state)
    LAST["scr"] = scr
    return ["".join(scr.cells.get((y, x), " ") for x in range(cols)).rstrip()
            for y in range(rows)]


screen = render(ns["new_state"]())
print("SCREEN_BEGIN")
print("\n".join(screen))
print("SCREEN_END")

left = ns["layout"](14, 53)["grid_left"]
grid_rows = [l for l in screen if l[left:left + 1] == "["]
print("GRID_ROWS", len(grid_rows))
starts = sorted({l.index("[") for l in grid_rows})
print("GRID_START_COLS", starts)
print("GRID_RECT_OK", len(grid_rows) == 4 and len(starts) == 1)

# The sum and its result share the display row, right after "=".
st = typed(["1", "+", "1", "="])
screen_sum = render(st)
# The sum has its row to itself; the buttons moved to the row below it.
print("DISPLAY_ROW", repr(screen_sum[2][1:6]))
print("DISPLAY_ROW_FREE", screen_sum[2].rstrip() == " 1+1=2")
print("BTN_ROW_ONLY", screen_sum[3].strip() == "[ c ] [DEL]")
# Both the buttons and the keypad end on the last usable column, which is what
# makes the block right-flushed rather than centred.
print("BTN_RIGHT", len(screen_sum[3].rstrip()), len(screen_sum[4].rstrip()))

# A sum longer than the display room keeps its tail, so digits just typed stay
# visible instead of being cut off at the left.
st = typed(list("1234567890123456789012345678901"))
screen_long = render(st)
print("LONG_TAIL", repr(screen_long[2].strip()[:12]))
print("LONG_FITS", len(screen_long[2].rstrip()) <= 53)

# A 36x10 screen still draws without overflowing.
screen36 = render(ns["new_state"](), 10, 36)
print("SMALL_OK", len(screen36) == 10)
# Keys must be bright text on the dark panel, never reverse video (a solid
# white block, which on this console showed white digits on a white box).
scr = LAST["scr"]
rev = 0
for (y, x), v in scr.attrs.items():
    if scr.cells.get((y, x)) == "7" and (v & curses.A_REVERSE):
        rev += 1
print("KEYS_NOT_REVERSED", rev == 0)

# Every glyph used must exist in the panel font (Lat15-Terminus 12x6). ÷ and ×
# were confirmed present before being used; this keeps a later edit from
# introducing a box glyph.
used = {c for l in screen for c in l} | {c for l in screen36 for c in l}
# Only glyphs the panel's 256-glyph font actually has: ÷ × are present, box
# drawing and arrows are not, so any of those appearing here is a bug.
allowed = set(" ÷×*-+=.<>[]/c|") | {c for c in used if c.isalnum()}
print("GLYPHS", used <= allowed, sorted(used - allowed))
PY

want() { grep -qxF "$2" "$WORK/keypad.out" && ok "$1" || bad "$1 (got: $(grep "${2%% *}" "$WORK/keypad.out" | head -1))"; }
if [ ! -s "$WORK/keypad.out" ]; then
    bad "the keypad probe produced no output"
else
want "typing 1 + 1 then = shows 1+1=2"                     "SUM '1+1=2'"
want "= on an empty sum does nothing"                     "EMPTY_EQ '' None"
want "Backspace removes the last character"               "BACKSPACE '12'"
want "c clears the sum and the result"                    "CLEAR '' None"
want "a digit after a result starts a new sum"            "DIGIT_AFTER_RESULT '7' None"
want "an operator after a result continues from it"       "OP_AFTER_RESULT '5*2=10'"
want "Backspace on a result clears the sum"               "BACKSPACE_ON_RESULT '' None"
want "the grid's x key multiplies"                        "TIMES '6*7=42'"
want "the grid's ÷ key divides"                           "DIVIDE '8/2=4'"
want "a second operator replaces the first"               "REPLACE_OP '5*'"
want "a leading minus is a negative number"               "LEADING_MINUS '-4'"
want "no other operator may start a sum"                  "LEADING_STAR '4'"
want "a bare . becomes 0."                                "LEADING_DOT '0.5'"
want "only one decimal point per number"                  "ONE_DOT '1.5'"
want "a dot after an operator starts 0."                  "DOT_AFTER_OP '1.5+0.'"
want "division by zero reports an error"                  "DIV_ZERO True"
want "the sum is capped to the panel row, not clipped"     "EXPR_CAP 51 51"
want "and refuses one more character at the cap"           "EXPR_CAP_HOLDS True"
want "DEL makes room again at the cap"                     "EXPR_CAP_AFTER_DEL True"
want "a decimal point cannot push past the cap"            "DOT_AT_CAP True"
want "Backspace clears the error"                         "ERR_BACKSPACE ''"
want "q and ESC both quit"                                "Q_EXITS True True"
want "the keypad is four 5-column cells wide"             "GRID_W 20"
want "the top buttons end at the keypad's right edge"     "ALIGNED True"
want "the keypad draws four rows"                         "GRID_ROWS 4"
want "all four rows start at the same column"             "GRID_RECT_OK True"
want "the sum has the display row to itself"                "DISPLAY_ROW_FREE True"
want "the buttons sit on their own row below it"          "BTN_ROW_ONLY True"
want "the buttons and the keypad end on the same column"   "BTN_RIGHT 52 52"
want "a long sum keeps its tail visible"                  "LONG_FITS True"
want "a 36x10 screen draws without overflow"              "SMALL_OK True"
want "the keys are not reverse video"                    "KEYS_NOT_REVERSED True"
grep -q "^GLYPHS True " "$WORK/keypad.out" && ok "every glyph drawn exists in the panel font" \
    || bad "an unknown glyph reached the screen ($(grep GL $WORK/keypad.out | head -1))"
grep -q "curses.error" "$WORK/keypad.out" && bad "a keypad screen overflowed" \
    || ok "no keypad screen overflowed"
fi

echo
if [ "$fail" = 0 ]; then echo "CALC OK"; else echo "CALC PROBLEM"; exit 1; fi
