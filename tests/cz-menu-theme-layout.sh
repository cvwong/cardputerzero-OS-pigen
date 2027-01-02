#!/bin/bash
# Layout test for cz-menu-theme: render main + a submenu, strip ANSI, and verify
# every line is exactly 53 columns and each screen fits the console row budget.
# Run: bash tests/cz-menu-theme-layout.sh
set -u
export LC_ALL=C.UTF-8
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../stage2/06-cpz-features/files/cz-menu-theme"
# cz-menu-theme sources the shared theme lib from /usr/local/lib, which does not
# exist on a dev machine, so point it at the copy in the source tree.
export CZ_THEME="$HERE/../stage2/06-cpz-features/files/cz-theme.sh"
export CZ_SIGNAL="$HERE/../stage2/06-cpz-features/files/cz-signal.sh"
export CZ_STANDBY="$HERE/../stage2/06-cpz-features/files/cz-standby.sh"
[ -r "$CZ_THEME" ] || { echo "missing $CZ_THEME"; exit 1; }
[ -r "$CZ_SIGNAL" ] || { echo "missing $CZ_SIGNAL"; exit 1; }
[ -r "$CZ_STANDBY" ] || { echo "missing $CZ_STANDBY"; exit 1; }
# Pin the standby config to a path that does not exist, so the idle timeout is
# the 5-minute default whatever happens to be in the developer's own $HOME.
export CZ_STANDBY_CONF="$HERE/../.cz-standby.conf.does-not-exist"
FUNCS="$(mktemp)"
WIRELESS="$(mktemp)"
WIRELESS_NONE="$(mktemp)"
trap 'rm -f "$FUNCS" "$WIRELESS" "$WIRELESS_NONE"' EXIT
# The header bars are read from /proc/net/wireless, which on a dev machine
# reports the host's own WiFi, so pin the source: -48 dBm is 4 bars, and a file
# with only its two header lines means "no interface is associated".
# cz-signal-bars.sh covers the rest of the mapping.
printf '%s\n' \
  'Inter-| sta-|   Quality        |   Discarded packets               | Missed | WE' \
  ' face | tus | link level noise |  nwid  crypt   frag  retry   misc | beacon | 22' \
  ' wlan1: 0000   62.  -48.  -256        0      0      0      0      7        0' > "$WIRELESS"
head -2 "$WIRELESS" > "$WIRELESS_NONE"
export CZ_WIRELESS="$WIRELESS"
# Load only the function/theme definitions, not the interactive main loop.
n=$(grep -n '^while :; do' "$SRC" | tail -1 | cut -d: -f1)
head -n $((n-1)) "$SRC" > "$FUNCS"
source "$FUNCS"
# Mock environment-dependent helpers so the test runs anywhere.
clear() { :; }
bat() { printf '%s' '85%'; }
bl()  { printf '%s' '60'; }
blm() { printf '%s' '100'; }
vol() { printf '%s' '40%'; }
temp() { printf '%s' '45.0°C'; }

# Render the real screens from cz-menu-theme rather than a hand-copied mirror, so
# this test cannot silently drift from the menu it is supposed to be checking.
# menu() draws the whole screen before reading a key, so feeding it the Back key
# makes it render exactly once and return without executing any menu command.
# Repeated so a stray earlier read cannot leave us looping on EOF.
Z='0000000000'
render_main()    { main_screen; }
render_sub()     { printf '%s' "$Z" | m_audio; }
render_system()  { printf '%s' "$Z" | m_system; }
render_display() { printf '%s' "$Z" | m_display; }
render_network() { printf '%s' "$Z" | m_network; }
render_eth()     { printf '%s' "$Z" | m_eth; }
render_notes()   { printf '%s' "$Z" | m_notes; }
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
check() {
    local label="$1" body="$2" bad=0 w l rows
    echo "----- $label -----"
    printf '%s\n' "$body"
    while IFS= read -r l; do
        w=${#l}; [ "$w" -ne 53 ] && { echo "  !! width $w (want 53): [$l]"; bad=1; }
    done <<< "$body"
    rows=$(printf '%s\n' "$body" | wc -l)
    # A render that silently produced too little would still satisfy the width
    # loop and the row budget, so require a plausible minimum as well.
    [ "$rows" -lt 6 ] && { echo "  !! only $rows rows - render looks empty/truncated"; bad=1; }
    echo "  rows=$rows (console=14, tmux~13)  widths_ok=$([ $bad = 0 ] && echo yes || echo NO)"
    [ "$bad" = 0 ] && [ "$rows" -le 13 ]
}
render_ask() { printf 'n' | ask "Reboot the device?"; }
main_s="$(render_main | strip)"; sub_s="$(render_sub | strip)"; sys_s="$(render_system | strip)"; disp_s="$(render_display | strip)"
net_s="$(render_network | strip)"; eth_s="$(render_eth | strip)"
notes_s="$(render_notes | strip)"
check "MAIN" "$main_s"; a=$?
check "AUDIO submenu" "$sub_s"; b=$?
check "SYSTEM submenu" "$sys_s"; s=$?
check "DISPLAY submenu" "$disp_s"; d=$?
# The Eth submenu is the one that overflowed: nine entries rendered 15 rows on a
# 14-row panel. Rendering it here is what keeps it at seven.
check "NETWORK submenu" "$net_s"; n=$?
check "ETH submenu" "$eth_s"; e=$?
# Key 4 moved from launching cz-record directly to opening this submenu, so it
# gets the same row-budget and width guarantee every other menu page has.
check "NOTES submenu" "$notes_s"; nt=$?
check "CONFIRM(ask)" "$(render_ask | strip)"; c=$?
# Status bar fields per context.
st=0
case "$main_s" in *"Battery:"*"Date:"*"Time:"*) ;; *) st=1 ;; esac
case "$sub_s" in *"Vol:"*) ;; *) st=1 ;; esac
case "$sys_s" in *"BL:"*"Temp:"*) ;; *) st=1 ;; esac
case "$disp_s" in *"BL:"*) ;; *) st=1 ;; esac
[[ "$main_s" =~ Time:\ [0-9][0-9]:[0-9][0-9](am|pm) ]] || { st=1; echo "  !! main Time not in am/pm"; }
echo "status fields (main=Battery/Date/Time, audio=Vol, system=BL/Temp, display=BL): $([ $st = 0 ] && echo OK || echo FAIL)"
# Header signal bars: title flush left, bars flush right in a fixed 4-column
# field, and the title in the same column whether or not wifi is up, so the
# heading cannot shift sideways when the radio connects or drops.
sig=0
title_col() { printf '%s' "${1%%CARDPUTER ZERO*}"; }
tl=$(printf '%s\n' "$main_s" | sed -n 2p)
case "$tl" in '║ CARDPUTER ZERO '*) ;; *) sig=1; echo "  !! title not flush left: [$tl]" ;; esac
case "$tl" in *'|||| ║') ;; *) sig=1; echo "  !! bars not flush right: [$tl]" ;; esac
# hdr_lite has no status line but shares the same title row.
tl_lite=$(hdr_lite "RECORDINGS" | strip | sed -n 2p)
case "$tl_lite" in '║ RECORDINGS '*'|||| ║') ;; *) sig=1; echo "  !! hdr_lite title row wrong: [$tl_lite]" ;; esac
# No associated interface: the field goes blank, the title stays put.
CZ_WIRELESS="$WIRELESS_NONE"
tl_none=$(render_main | strip | sed -n 2p)
CZ_WIRELESS="$WIRELESS"
case "$tl_none" in *'|'*) sig=1; echo "  !! bars shown with no wifi: [$tl_none]" ;; esac
[ "$(title_col "$tl")" = "$(title_col "$tl_none")" ] \
    || { sig=1; echo "  !! title moved when wifi dropped"; }
[ "${#tl_none}" -eq 53 ] || { sig=1; echo "  !! no-wifi title row is ${#tl_none} wide, want 53"; }
# CONFIRM is a modal question, not a menu page: still centred, still no bars.
tl_ask=$(render_ask | strip | sed -n 2p)
case "$tl_ask" in *'|'*) sig=1; echo "  !! CONFIRM dialog grew bars: [$tl_ask]" ;; esac
case "$tl_ask" in '║ CONFIRM'*) sig=1; echo "  !! CONFIRM title lost its centring: [$tl_ask]" ;; esac
echo "header signal bars (left title, right 4-col field, stable with no wifi): $([ $sig = 0 ] && echo OK || echo FAIL)"
# Every key the main screen advertises must have a matching case branch in the
# real script, and every case branch must be advertised. This is what catches a
# menu edit that updated the labels but forgot the dispatch, or the reverse.
bind=0
rendered=$(printf '%s\n' "$main_s" | grep -v 'Battery:' \
    | grep -oE '[0-9] [A-Z][A-Za-z]*' | awk '{print $1}' | sort -u)
dispatched=$(grep -oE '^      [0-9]\)' "$SRC" | grep -oE '[0-9]' | sort -u)
# NB: do not reuse a/b/s/d/c here -- those hold the check() results.
for key in $rendered; do
    printf '%s\n' "$dispatched" | grep -qx "$key" \
        || { echo "  !! main screen shows key $key but no case branch handles it"; bind=1; }
done
for key in $dispatched; do
    printf '%s\n' "$rendered" | grep -qx "$key" \
        || { echo "  !! case branch $key is not shown on the main screen"; bind=1; }
done
echo "main screen keys match the case dispatch: $([ $bind = 0 ] && echo OK || echo FAIL)"
echo "  rendered=[$(echo $rendered | tr -s ' ')] dispatched=[$(echo $dispatched | tr -s ' ')]"
# The set comparison above cannot catch a half-swap: moving a label to another
# key without moving its action leaves both digit sets identical while the menu
# lies about what each key does. Verified blind - reverting only key 4's action
# after the WiFi/Recorder swap still reported LAYOUT OK. So pair each rendered
# label with a marker that must appear in the command its key dispatches.
declare -A EXPECT=( [Photo]=m_camera [Music]=cz-music [News]=cz-news
                    [Notes]=m_notes [Calculator]=cz-calc
                    [Calendar]=cz-cal
                    [System]=m_system [Network]=m_network [Files]=cz-files [Logout]=do_logout )
CASELINES=$(grep -E '^      [0-9]\)' "$SRC" | sed 's/^      //')
pair=0
while read -r key label; do
    [ -n "$key" ] || continue
    if [ -z "${EXPECT[$label]:-}" ]; then
        echo "  !! no expectation recorded for label '$label' on key $key"; pair=1; continue
    fi
    cmd=$(printf '%s\n' "$CASELINES" | awk -v k="$key" 'BEGIN{FS=") "} $1==k {print $2}')
    case "$cmd" in
      *"${EXPECT[$label]}"*) ;;
      *) echo "  !! key $key shows '$label' but dispatches: ${cmd:-<nothing>}"; pair=1 ;;
    esac
done < <(printf '%s\n' "$main_s" | grep -v 'Battery:' | grep -oE '[0-9] [A-Z][A-Za-z]*' | sort -u)
echo "each key's label matches the action it dispatches: $([ $pair = 0 ] && echo OK || echo FAIL)"
# Key 1 opens a Photo submenu: Camera launches cz-camera, Photos launches cz-photos.
# Both menus must carry it, nothing may require the M5 CameraApp, and the Camera
# row must still gate on cz-camera-present so a board without a sensor does not
# drop into an app that would report a camera error.
cam=0
for m in "$SRC" "$HERE/../stage2/06-cpz-features/files/cz-menu"; do
    grep -q 'm_camera ()' "$m" || grep -q 'm_camera()' "$m" \
        || { cam=1; echo "  !! $(basename "$m"): no m_camera submenu"; }
    grep -q '"Camera".*cz-camera' "$m" \
        || { cam=1; echo "  !! $(basename "$m"): Photo submenu has no Camera row"; }
    # The '!' no-pause marker must lead the whole command string: menu() only
    # strips it from the start, and a mid-string '!cz-camera' makes bash look
    # for a command literally named "!cz-camera".
    grep -q '"Camera" '"'"'!if cz-camera-present' "$m" \
        || { cam=1; echo "  !! $(basename "$m"): Camera row's ! marker is not at the start"; }
    grep -q '"Photos".*cz-photos' "$m" \
        || { cam=1; echo "  !! $(basename "$m"): Camera submenu has no Photos row"; }
    grep -q 'cz-camera-present' "$m" \
        || { cam=1; echo "  !! $(basename "$m"): Camera row does not check for a sensor"; }
    if grep -q 'need camera_app' "$m"; then
        cam=1; echo "  !! $(basename "$m"): Camera still requires the M5 camera_app"; fi
done
echo "Photo submenu shoots via cz-camera and shows via cz-photos: $([ $cam = 0 ] && echo OK || echo FAIL)"
# ask must confirm only on y/Y; anything else (incl. Enter) is No.
printf 'y'  | ask "Q?" >/dev/null; r1=$?
printf 'Y'  | ask "Q?" >/dev/null; r2=$?
printf 'n'  | ask "Q?" >/dev/null; r3=$?
printf '\n' | ask "Q?" >/dev/null; r4=$?
beh=0; [ "$r1" = 0 ] && [ "$r2" = 0 ] && [ "$r3" = 1 ] && [ "$r4" = 1 ] || beh=1
echo "ask accepts y/Y only (y=$r1 Y=$r2 n=$r3 enter=$r4): $([ $beh = 0 ] && echo OK || echo FAIL)"
# DJI 4G lives in the NETWORK submenu as its fifth entry. It used to be a `d`
# key on the main screen; a dongle is a network interface, so it moved in with
# WiFi/Eth/Recon/SSH and the main screen lost its hint line. Pin the entry, the
# dispatch, the absence of the old main-screen branch, and the marker
# dj4ghub's installer looks for (without it, that installer would patch a
# second entry in).
dj=0
case "$net_s" in *"DJI 4G"*) ;; *) dj=1; echo "  !! NETWORK submenu has no DJI 4G entry";; esac
case "$main_s" in *"DJI 4G"*) dj=1; echo "  !! main screen still mentions DJI 4G";; esac
for m in "$SRC" "$HERE/../stage2/06-cpz-features/files/cz-menu"; do
    grep -q "\"DJI 4G\"[[:space:]]*'!need dji4ghub && dji4ghub compact'" "$m" \
        || { dj=1; echo "  !! $(basename "$m"): DJI 4G entry does not dispatch dji4ghub compact"; }
done
grep -qE '^      d\|D\) need dji4ghub && dji4ghub compact' "$SRC" \
    && { dj=1; echo "  !! main loop still has the retired d|D) branch"; }
grep -q 'DJI4GHUB_LAUNCHER' "$SRC" \
    || { dj=1; echo "  !! launcher lacks the DJI4GHUB_LAUNCHER marker"; }
echo "DJI 4G is a NETWORK entry and no longer a main-screen key: $([ $dj = 0 ] && echo OK || echo FAIL)"
# SSH lives in Network; CLI lives in System, taking the slot Calculator vacated
# when it moved out to main-screen key 6. Pin the entries and their dispatch in
# BOTH menus: the plain fallback must stay in step with the themed default.
sc=0
case "$net_s" in *"SSH"*) ;; *) sc=1; echo "  !! NETWORK submenu lost the SSH entry";; esac
case "$sys_s" in *"CLI"*) ;; *) sc=1; echo "  !! SYSTEM submenu lost the CLI entry";; esac
# Calculator must have LEFT System, not been copied. System renders at 13 rows
# already, so leaving it in while adding CLI would overflow the panel.
case "$sys_s" in *"Calculator"*) sc=1; echo "  !! Calculator is still in SYSTEM - it moved to main key 6";; esac
case "$sys_s" in *" IR"*) ;; *) sc=1; echo "  !! SYSTEM submenu has no IR entry";; esac
# Key 5 opens the calendar itself, and ESC from it lands in the Calendar
# submenu: the dispatch must run cz-cal and then enter m_cal, in both menus.
cal=0
for m in "$SRC" "$HERE/../stage2/06-cpz-features/files/cz-menu"; do
    grep -q '5) need cz-cal && cz-cal; m_cal ;;' "$m" \
        || { cal=1; echo "  !! $(basename "$m"): key 5 does not open cz-cal then the submenu"; }
done
grep -q '5) m_cal ;;' "$SRC" \
    && { cal=1; echo "  !! key 5 still goes straight to the submenu only"; } || true
echo "key 5 opens the calendar, ESC lands in its submenu: $([ $cal = 0 ] && echo OK || echo FAIL)"
for m in "$SRC" "$HERE/../stage2/06-cpz-features/files/cz-menu"; do
    grep -q "\"SSH\"[[:space:]]*'cz-ssh'" "$m" \
        || { sc=1; echo "  !! $(basename "$m"): SSH entry does not dispatch cz-ssh"; }
    grep -q "\"CLI\"[[:space:]]*'!clear; tmux" "$m" \
        || { sc=1; echo "  !! $(basename "$m"): CLI entry does not dispatch tmux"; }
    grep -q "\"IR\"[[:space:]]*'!m_ir'" "$m" \
        || { sc=1; echo "  !! $(basename "$m"): IR entry does not open m_ir"; }
done
echo "SSH/CLI entries present and dispatched in both menus: $([ $sc = 0 ] && echo OK || echo FAIL)"
# Calculator was promoted to main key 6 and System pushed to 7. Pin both arms in
# BOTH menus, and that the old key-7 tmux arm is gone rather than left behind.
calc6=0
for m in "$SRC" "$HERE/../stage2/06-cpz-features/files/cz-menu"; do
    bn=$(basename "$m")
    grep -q '^      6) need cz-calc && cz-calc ;;' "$m" \
        || { calc6=1; echo "  !! $bn: key 6 does not run cz-calc"; }
    grep -q '^      7) m_system ;;' "$m" \
        || { calc6=1; echo "  !! $bn: key 7 does not open the System submenu"; }
    grep -q '^      7) clear; tmux' "$m" \
        && { calc6=1; echo "  !! $bn: key 7 still launches tmux directly"; }
done
echo "key 6 Calculator, key 7 System, in both menus: $([ $calc6 = 0 ] && echo OK || echo FAIL)"
# Key 4 opens a Notes submenu: Pocket Notes (the vendored pocket-note app, via
# cz-pocket) and the Recorder. Pin both entries plus the key-4 dispatch in BOTH
# menus. A relocated entry is easy to drop or to leave pointing at the old
# launch, and the label/action pairing check above only covers the main screen,
# not what a submenu dispatches.
nsub=0
for lbl in "Pocket Notes" "Recorder"; do
    case "$notes_s" in *"$lbl"*) ;; *) nsub=1; echo "  !! NOTES submenu lost the $lbl entry";; esac
done
# bn, not b: b holds the AUDIO submenu check result and feeds the final tally.
for m in "$SRC" "$HERE/../stage2/06-cpz-features/files/cz-menu"; do
    bn=$(basename "$m")
    grep -q "\"Pocket Notes\"[[:space:]]*'cz-pocket'" "$m" \
        || { nsub=1; echo "  !! $bn: Pocket Notes does not dispatch cz-pocket"; }
    grep -q "\"Recorder\"[[:space:]]*'!cz-record'" "$m" \
        || { nsub=1; echo "  !! $bn: Recorder does not dispatch cz-record"; }
    grep -q '^      4) m_notes ;;' "$m" \
        || { nsub=1; echo "  !! $bn: key 4 does not open the Notes submenu"; }
done
echo "Notes submenu entries present and dispatched in both menus: $([ $nsub = 0 ] && echo OK || echo FAIL)"
echo
if [ "$a" = 0 ] && [ "$b" = 0 ] && [ "$s" = 0 ] && [ "$d" = 0 ] && [ "$c" = 0 ] && [ "$n" = 0 ] && [ "$e" = 0 ] && [ "$nt" = 0 ] && [ "$beh" = 0 ] && [ "$st" = 0 ] && [ "$bind" = 0 ] && [ "$sig" = 0 ] && [ "$pair" = 0 ] && [ "$dj" = 0 ] && [ "$sc" = 0 ] && [ "$nsub" = 0 ] && [ "$cal" = 0 ] && [ "$calc6" = 0 ]; then echo "LAYOUT OK"; else echo "LAYOUT PROBLEM"; exit 1; fi
