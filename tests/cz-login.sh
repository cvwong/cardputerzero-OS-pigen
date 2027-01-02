#!/bin/bash
# Tests for cz-login, the tty1 login program that replaces /bin/login.
#
# Two layers:
#   * source/wiring checks that need nothing but grep: the getty drop-in passes
#     -l, the file is installed root-owned and executable, python3-pam is
#     declared, and the program never compares a password itself.
#   * a real run under a pty with a stub PAM module, which is what makes "the
#     prompt stays on the same row after a wrong password" verifiable rather
#     than a claim.
# Run: bash tests/cz-login.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
LOGIN="$REPO/stage2/06-cpz-features/files/cz-login"
GETTY="$REPO/stage2/06-cpz-features/files/10-cz-issue.conf"
INSTALL="$REPO/stage2/06-cpz-features/01-run.sh"
PKGS="$REPO/stage2/06-cpz-features/00-packages"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

[ -f "$LOGIN" ] || { bad "cz-login not found at $LOGIN"; exit 1; }
python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$LOGIN" \
    && ok "cz-login parses" || bad "cz-login has a syntax error"
[ -x "$LOGIN" ] && ok "cz-login is executable" || bad "cz-login is not executable"

echo "=== wiring ==="
grep -q -- "-l /usr/local/sbin/cz-login" "$GETTY" \
    && ok "getty@tty1 launches cz-login with -l" \
    || bad "the getty drop-in does not use cz-login"
grep -qE "agetty .*-o '-- \\\\\\\\u'" "$GETTY" \
    && ok "agetty still passes the typed name to it" \
    || bad "agetty no longer passes the username"
grep -qF 'files/cz-login "${ROOTFS_DIR}/usr/local/sbin/cz-login"' "$INSTALL" \
    && ok "cz-login is installed" || bad "cz-login is not installed"
grep -qE 'install -D -m 0755 files/cz-login' "$INSTALL" \
    && ok "and installed 0755 root-owned (agetty's default)" \
    || bad "cz-login has the wrong mode"
grep -q '^python3-pam$' "$PKGS" && bad "python3-pam is still declared (the binding is out of the auth path)" \
    || ok "python3-pam is no longer required"
grep -q '^libpam0g-dev$' "$PKGS" \
    && ok "libpam0g-dev is declared for the C helper's headers" \
    || bad "libpam0g-dev not declared"
grep -q 'libpam0g' "$INSTALL" || true
# The whole point: authentication must go through PAM, never a hand-written
# comparison of /etc/shadow.
grep -q "cz-login-auth" "$LOGIN" && ok "authentication uses the C PAM helper" \
    || bad "cz-login does not call cz-login-auth"
grep -q "import PAM" "$LOGIN" && bad "cz-login still uses the python3-pam binding" \
    || ok "the python3-pam binding is gone from cz-login"
# A mention in a comment explains the design; what must not exist is code that
# opens the password file or hashes against it.
# Strip the module docstring first: it explains what the program does NOT do,
# and "Nothing here reads /etc/shadow" is a description, not a file access.
CODE=$(python3 - "$LOGIN" <<'CODE'
import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
lines = open(sys.argv[1]).read().splitlines()
start = 1
if (tree.body and isinstance(tree.body[0], ast.Expr)
        and isinstance(tree.body[0].value, ast.Constant)
        and isinstance(tree.body[0].value.value, str)):
    start = tree.body[0].end_lineno
print("\n".join(lines[start:]))
CODE
)
if printf '%s\n' "$CODE" | grep -q "/etc/shadow"; then
    bad "cz-login code reads /etc/shadow itself"
else
    ok "cz-login never reads /etc/shadow"
fi
if printf '%s\n' "$CODE" | grep -q "crypt"; then
    bad "cz-login implements password hashing"
else
    ok "cz-login implements no password hashing"
fi
# A refusal must be the answer when PAM is missing, not a fallback that lets
# anyone in.
grep -q "helper missing" "$LOGIN" \
    && ok "a missing helper refuses the login" \
    || bad "no refusal path for a missing helper"
# The failure must not write a newline before redrawing.
if grep -q 'b"\\r\\n".*FAIL_TEXT' "$LOGIN"; then
    bad "the failure writes a newline, which is exactly the scrolling bug"
else
    ok "the failure message does not write a newline"
fi
grep -q 'FAIL_TEXT' "$LOGIN" && ok "a failure message exists" || bad "no failure message"
# /bin/login chowns the tty to the user; su -l never does, so without this the
# console stays root:tty 0600 and panel apps cannot switch the VT to graphics
# mode - observed on the device as console text over the viewfinder.
grep -q "def hand_over_tty" "$LOGIN" \
    && ok "the tty is handed to the user at login" \
    || bad "no tty handover (console stays root-owned)"
grep -q "os.chown(os.ttyname(0)" "$LOGIN" \
    && ok "the handover chowns the login tty" || bad "no tty chown"
grep -q "hand_over_tty(user)" "$LOGIN" \
    && ok "and it runs before the session starts" \
    || bad "the handover is never called"

echo "=== a real run under a pty, with a stub PAM ==="
mkdir -p "$WORK/stub"
cat > "$WORK/stub/cz-login-auth" <<'SH'
#!/bin/sh
# Stub for the C PAM helper: accepts "secret" and records the username it was
# called with, so the pty test proves cz-login passes the right name and pipes
# the password.
printf '%s
' "$1" > "$WORK/auth.user"
IFS= read -r pw
[ "$pw" = "secret" ] && exit 0 || exit 1
SH
chmod +x "$WORK/stub/cz-login-auth"
cat > "$WORK/stub/su" <<SH
#!/bin/sh
printf '%s\n' "\$@" > "$WORK/su.args"
echo SU_CALLED
SH
chmod +x "$WORK/stub/su"

# pyte is a development dependency, not an image one: prefer a venv that has it
# and fall back to the system python, which reports SKIP if it does not.
PYPY=python3
for cand in /tmp/pvq/bin/python /tmp/pv/bin/python; do
    [ -x "$cand" ] && "$cand" -c "import pyte" 2>/dev/null && { PYPY=$cand; break; }
done
"$PYPY" - "$LOGIN" "$WORK" <<'PY' > "$WORK/run.out" 2>&1
import fcntl, os, pty, select, struct, sys, termios, time

login, work = sys.argv[1], sys.argv[2]
try:
    import pyte
except ImportError:
    print("SKIP: pyte not installed")
    raise SystemExit(0)

COLS, ROWS = 53, 14
env = dict(os.environ, CZ_LOGIN_AUTH=work + "/stub/cz-login-auth",
           TERM="xterm", COLUMNS=str(COLS), LINES=str(ROWS), LC_ALL="C.UTF-8")
env["PATH"] = work + "/stub:" + env["PATH"]

screen = pyte.Screen(COLS, ROWS)
stream = pyte.Stream(screen)


def run(args, sends, settle=1.6):
    """Start cz-login, send bytes, return the screen as a list of rows."""
    m, s = pty.openpty()
    fcntl.ioctl(m, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
    pid = os.fork()
    if pid == 0:
        os.setsid()
        fcntl.ioctl(s, termios.TIOCSCTTY, 0)
        os.dup2(s, 0); os.dup2(s, 1); os.dup2(s, 2)
        os.execve(login, [login] + args, env)
    os.close(s)
    screen.reset()
    for data, wait in sends:
        if data:
            # Write one byte at a time, with a pause before each: the program
            # turns echo off only after it has written the prompt, and a whole
            # line pushed in one write would be echoed by the kernel before that
            # happens. A human typing is always slower than the prompt, so this
            # is also the realistic path.
            for byte in data:
                time.sleep(0.03)
                os.write(m, bytes([byte]))
        end = time.time() + wait
        while time.time() < end:
            r, _, _ = select.select([m], [], [], 0.05)
            if r:
                try:
                    d = os.read(m, 4096)
                except OSError:
                    break
                if not d:
                    break
                stream.feed(d.decode("utf-8", "replace"))
    time.sleep(settle)
    while True:
        r, _, _ = select.select([m], [], [], 0.2)
        if not r:
            break
        try:
            d = os.read(m, 4096)
        except OSError:
            break
        if not d:
            break
        stream.feed(d.decode("utf-8", "replace"))
    # Kill before reaping: a run that ended at a password prompt is still
    # waiting on input, so waitpid(pid, 0) would block for ever.
    try:
        os.kill(pid, 9)
    except ProcessLookupError:
        pass
    try:
        os.waitpid(pid, 0)
    except ChildProcessError:
        pass
    os.close(m)
    return [line.rstrip() for line in screen.display]


# 1. A wrong password keeps the same row and the same prompt; a newline would
#    push "Password:" down to row 1.
# The failure message is on screen for MESSAGE_SECONDS, so capture during it:
# the program writes it immediately, waits, then clears the row for the next
# prompt. Sampling after the wait would only ever see the redrawn prompt.
rows = run(["alice"], [(b"wrong\r", 0.2), (b"", 0.35)], settle=0.0)
print("FAIL_ROW0", repr(rows[0]))
print("FAIL_ROW1", repr(rows[1]))
print("FAIL_NEWLINE", rows[1].strip() == "")
print("FAIL_MESSAGE", "wrong password" in rows[0])

# 2. The correct password goes to su with -l, as that user.
rows = run(["alice"], [(b"secret\r", 1.6)], settle=0.4)
print("OK_OUTPUT", any("SU_CALLED" in r for r in rows))
args = ""
try:
    args = open(work + "/su.args").read().strip()
except OSError:
    pass
args = args.replace("\a", " ").split()
print("SU_ARGS", args)

# 3. No username on argv: the program asks for it itself, then for the password.
rows = run([], [(b"bob\r", 0.5), (b"secret\r", 1.0)], settle=0.4)
print("SELF_USER", "login:" in rows[0], any("Password:" in r for r in rows))
print("SELF_OK", any("SU_CALLED" in r for r in rows))

# 4. Three failures and it gives up with a message, still without scrolling far.
rows = run(["alice"], [(b"a\r", 1.5), (b"b\r", 1.5), (b"c\r", 1.5)], settle=0.5)
print("GIVEUP", any("too many" in r.lower() for r in rows))

# 5. An empty password is refused without a PAM round trip.
rows = run(["alice"], [(b"\r", 0.6)], settle=0.3)
print("EMPTY_REFUSED", not any("SU_CALLED" in r for r in rows))
PY

interp() { grep -qxF "$2" "$WORK/run.out" && ok "$1" || bad "$1 (got: $(grep "${2%% *}" "$WORK/run.out" | head -1))"; }
if [ ! -s "$WORK/run.out" ]; then
    bad "the pty run produced no output"
elif grep -q "^SKIP" "$WORK/run.out"; then
    printf 'SKIP: pyte not installed, wiring checks only\n'
else
    grep -q "FAIL_NEWLINE True" "$WORK/run.out" \
        && ok "a wrong password does not push the prompt down a row" \
        || bad "a wrong password moved the prompt: $(grep FAIL_ROW1 "$WORK/run.out")"
    grep -q "FAIL_MESSAGE True" "$WORK/run.out" \
        && ok "and the failure message is shown on that same row" \
        || bad "no failure message appeared: $(grep FAIL_ROW0 "$WORK/run.out")"
    grep -q "FAIL_ROW0 'wrong password - try again'" "$WORK/run.out" \
        && ok "the message replaces the password line" \
        || bad "unexpected failure row: $(grep FAIL_ROW0 "$WORK/run.out")"
    grep -q "OK_OUTPUT True" "$WORK/run.out" \
        && ok "a correct password starts the session" \
        || bad "a correct password did not reach su"
    grep -qx "SU_ARGS \['-l', 'alice'\]" "$WORK/run.out" \
        && ok "the session is started as that user with a login shell" \
        || bad "su was called as: $(grep SU_ARGS "$WORK/run.out")"
    grep -q "SELF_USER True True" "$WORK/run.out" \
        && ok "with no name on argv it prompts for username then password" \
        || bad "the self-prompt path is wrong: $(grep SELF_USER "$WORK/run.out")"
    grep -q "SELF_OK True" "$WORK/run.out" \
        && ok "and that path also logs in" || bad "the self-prompt path did not log in"
    grep -q "GIVEUP True" "$WORK/run.out" \
        && ok "three failures end the attempt with a message" \
        || bad "no give-up message after three failures"
    grep -q "EMPTY_REFUSED True" "$WORK/run.out" \
        && ok "an empty password never reaches su" \
        || bad "an empty password logged in"
fi

echo "=== the C helper ==="
H="$HERE/../stage2/06-cpz-features/files/cz-login-auth"
[ -s "$H/cz-login-auth.c" ] && ok "cz-login-auth.c is present" || bad "cz-login-auth.c missing"
grep -q 'pam_start("login"' "$H/cz-login-auth.c" \
    && ok "the helper uses PAM's login stack" || bad "the helper does not use the login stack"
grep -q 'PAM_PROMPT_ECHO_OFF' "$H/cz-login-auth.c" \
    && ok "and answers only the secret prompt" || bad "the helper answers every prompt"
grep -q 'strdup' "$H/cz-login-auth.c" \
    && ok "the reply is allocated per response" || bad "the reply is not allocated"
# The helper must never see the password on argv or in the environment: only on stdin.
grep -q 'fgets(g_password' "$H/cz-login-auth.c" \
    && ok "the password is read from stdin" || bad "the password is not read from stdin"
grep -qE 'argv.*pass|getenv.*pass' "$H/cz-login-auth.c" \
    && bad "the password could come from argv/env" \
    || ok "the password is never on argv or in the environment"
grep -qF 'files/cz-login-auth/cz-login-auth.c' "$INSTALL" \
    && ok "the helper is built in the image" || bad "cz-login-auth is not built"
grep -q -- '--reinstall /tmp/cz-login-auth' "$INSTALL" \
    && ok "and its deb is installed" || bad "the helper deb is not installed"
grep -q 'apt-get purge -y libpam0g-dev' "$HERE/../stage2/07-trim/01-run.sh" \
    && ok "07-trim purges the PAM headers" || bad "libpam0g-dev is not purged"

echo
if [ "$fail" = 0 ]; then echo "CZ-LOGIN OK"; else echo "CZ-LOGIN PROBLEM"; exit 1; fi
