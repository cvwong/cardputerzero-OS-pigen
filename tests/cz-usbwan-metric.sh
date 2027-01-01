#!/bin/bash
# Tests for the USB-4G default-route guard (NetworkManager dispatcher) and for
# the news reader's WiFi-pinned fetching.
#
# Why these exist: on 2026-12-31 the device came back from a reboot off the LAN
# entirely. `ip route` showed the DJI dongle holding the default route at metric
# 100 against WiFi's 600, so all traffic — DNS included — left through a 4G link
# with no usable data plan. Two independent guards are tested here:
#   1. the dispatcher raises any USB WAN link's metric, so WiFi wins whenever
#      WiFi is up, while dji4g's explicit `route add` (metric 50) still wins
#      when 4G is asked for;
#   2. the reader binds its sockets to the WiFi address, so feed traffic leaves
#      by WiFi even if the route table disagrees.
#
# Runs offline: nmcli is stubbed, and the reader's fetch goes to a local fixture
# server. Nothing here touches the network or the real NetworkManager.
# Run: bash tests/cz-usbwan-metric.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
DISP="$REPO/stage2/02-net-tweaks/files/cz-usbwan-metric"
NETRUN="$REPO/stage2/02-net-tweaks/01-run.sh"
READER="$REPO/stage2/06-cpz-features/files/cz-news-src/reader.py"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
ck()  { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (wanted '$2', got: $(printf '%s' "$3" | head -3 | tr '\n' '|'))" ;; esac; }

[ -f "$DISP" ] || { bad "missing $DISP"; exit 1; }
bash -n "$DISP" && ok "dispatcher parses" || bad "dispatcher has a syntax error"
bash -n "$NETRUN" && ok "02-net-tweaks/01-run.sh parses" || bad "01-run.sh syntax"
grep -qF 'etc/NetworkManager/dispatcher.d/50-cz-usbwan-metric' "$NETRUN" \
    && ok "dispatcher installed into NetworkManager's dispatcher dir" \
    || bad "dispatcher is not installed"

# ------------------------------------------------------- dispatcher logic ----
# nmcli and ip are stubbed: what matters is that usb interfaces are raised and
# WiFi/ethernet interfaces are left alone.
STUB="$WORK/bin"; mkdir -p "$STUB"
cat > "$STUB/nmcli" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_DIR/calls"
case "$*" in
  *"device show"*) printf '%s\n' "GENERAL.CONNECTION:$STUB_CONN" ;;
  *"-g ipv4.route-metric connection show"*) printf '%s\n' "$STUB_METRIC" ;;
  *"connection modify"*) echo MODIFIED >> "$STUB_DIR/modified" ;;
  *"connection up"*) echo UP >> "$STUB_DIR/up" ;;
esac
exit 0
EOF
chmod +x "$STUB/nmcli"
export STUB_DIR="$WORK" PATH="$STUB:$PATH"

run_disp() {  # run_disp <iface> <state> — sets rc, output in $out
    out=$(STUB_CONN="${STUB_CONN:-Conn}" STUB_METRIC="${STUB_METRIC:--1}" \
          bash "$DISP" "$1" "$2" 2>&1); rc=$?
}

: > "$WORK/calls"; : > "$WORK/modified"; : > "$WORK/up"
STUB_CONN="Wired connection 2"; STUB_METRIC="-1"
run_disp usb0 up
[ "$(cat "$WORK/modified")" = MODIFIED ] \
    && ok "usb0 up with the default metric is raised" \
    || bad "usb0 was not raised"
ck "the metric it sets is the documented 900" "900" "$(cat "$WORK/modified"; cat "$WORK/calls")"
ck "the connection is re-activated so the route changes now" "UP" "$(cat "$WORK/up")"

# Idempotent: already-900 must not be rewritten or bounced.
: > "$WORK/modified"; : > "$WORK/up"
STUB_METRIC="900"
run_disp usb0 up
[ ! -s "$WORK/modified" ] && ok "an already-raised connection is left alone" \
    || bad "it re-modified a connection that was already at 900"

# Other interfaces must never be touched.
for iface in wlan1 eth0 lo; do
    : > "$WORK/modified"
    STUB_CONN="other" STUB_METRIC="-1"
    run_disp "$iface" up
    [ ! -s "$WORK/modified" ] && ok "$iface is not modified" \
        || bad "$iface was modified, which would change WiFi's metric"
done

# A dongle-shaped name in its other forms is caught too.
for iface in enx00e04c1234 usb1 wwan0; do
    : > "$WORK/modified"
    STUB_CONN="conn-$iface" STUB_METRIC="-1"
    run_disp "$iface" connected
    [ -s "$WORK/modified" ] && ok "$iface (USB WAN shape) is raised" \
        || bad "$iface was not recognised as a USB WAN link"
done

# Down events must not modify anything.
: > "$WORK/modified"
STUB_CONN="Conn" STUB_METRIC="-1"
run_disp usb0 down
[ ! -s "$WORK/modified" ] && ok "a down event changes nothing" \
    || bad "a down event modified the connection"

# No connection name (nmcli prints --) must be a clean no-op, not an error.
: > "$WORK/modified"
STUB_CONN="--" STUB_METRIC="-1"
run_disp usb0 up
[ ! -s "$WORK/modified" ] && ok "an unknown connection name is a clean no-op" \
    || bad "it tried to modify a connection called --"

# Ordering claim in the docstring: 4G explicit (50) < WiFi (600) < dongle spare.
grep -q 'CONNMETRIC=900' "$DISP" && ok "the spare metric is 900 as documented" \
    || bad "CONNMETRIC is not 900"
grep -q 'metric 50' "$REPO/stage2/06-cpz-features/files/dji4g-src/dji4g" \
    && ok "dji4g's explicit 4G route is still metric 50 (it outranks both)" \
    || bad "dji4g no longer installs a metric-50 route"

# ------------------------------------------------- reader WiFi binding ------
python3 -c "import sys; compile(open(sys.argv[1]).read(), sys.argv[1], 'exec')" "$READER" \
    && ok "reader.py compiles" || bad "reader.py syntax"
grep -q 'def wifi_address' "$READER" && ok "reader resolves a WiFi address" \
    || bad "reader has no WiFi address resolution"
grep -q 'source_address' "$READER" && ok "reader binds connections to that address" \
    || bad "reader does not bind its sockets"

# Real behaviour: with a WiFi address present, fetch must still work through the
# bound opener (a bad binding would break every fetch).
PORT=$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
)
mkdir -p "$WORK/site"
printf '<rss version="2.0"><channel><item><title>T</title><link>http://x/1</link></item></channel></rss>' \
    > "$WORK/site/feed.xml"
python3 - "$WORK/site" "$PORT" <<'PY' >/dev/null 2>&1 &
import functools, http.server, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), handler).serve_forever()
PY
SRV=$!
for _ in $(seq 1 40); do
    python3 -c "import urllib.request,sys; urllib.request.urlopen('http://127.0.0.1:$PORT/feed.xml',timeout=0.4)" 2>/dev/null && break
    sleep 0.1
done
out=$(python3 - "$READER" "$PORT" <<'PY' 2>&1
import sys, os
reader, port = sys.argv[1], sys.argv[2]
ns = {"__name__": "r"}
exec(compile(open(reader).read(), reader, "exec"), ns)
print("WIFI:", ns["wifi_address"]())
# Force the bound opener to exist regardless of the host's own interfaces, so
# this asserts the binding path rather than the machine's NIC names.
ns["_OPENER"] = ns["opener_for"]("127.0.0.1")
items = ns["parse_feed"](ns["fetch"]("http://127.0.0.1:%s/feed.xml" % port), "u")[0]
print("BOUND_FETCH_ITEMS:", len(items))
# And with no address at all it must still fetch (no WiFi is not a hard failure
# for the fetch layer; the reader still works on a wired-only host).
ns["_OPENER"] = None
items = ns["parse_feed"](ns["fetch"]("http://127.0.0.1:%s/feed.xml" % port), "u")[0]
print("UNBOUND_FETCH_ITEMS:", len(items))
PY
)
kill "$SRV" 2>/dev/null
ck "a bound-opener fetch still returns items" "BOUND_FETCH_ITEMS: 1" "$out"
ck "an unbound fetch still returns items" "UNBOUND_FETCH_ITEMS: 1" "$out"
ck "the reader reports the WiFi address it found" "WIFI:" "$out"

# Two adapters is this board's normal state (wlan0 and wlan1), so the choice
# between them must follow the route, not the alphabet. wlan0 sorting first
# would otherwise win even when it is the disconnected one.
out=$(python3 - "$READER" <<'PY' 2>&1
import sys, os
reader = sys.argv[1]
ns = {"__name__": "r"}
exec(compile(open(reader).read(), reader, "exec"), ns)

def select(wifi, routed, addrs, up):
    real_open = open
    class Fake:
        def __init__(self, text): self.text = text
        def read(self): return self.text
        def __enter__(self): return self
        def __exit__(self, *a): return False
    def fake_open(path, *a, **k):
        if path.startswith("/sys/class/net/") and path.endswith("/operstate"):
            name = path.split("/")[4]
            return Fake("up" if name in up else "down")
        return real_open(path, *a, **k)
    ns["open"] = fake_open
    ns["os"].listdir = lambda p: wifi + ["lo", "usb0"] if p == "/sys/class/net" else []
    ns["default_route_device"] = lambda: routed
    def addr(n):
        if n in addrs: return addrs[n]
        raise OSError()
    ns["socket_address"] = addr
    return ns["wifi_address"]()

print("ROUTED_WLAN1", select(["wlan0", "wlan1"], "wlan1",
      {"wlan0": "10.0.0.5", "wlan1": "192.168.52.249"}, {"wlan1"}))
print("ROUTED_WLAN0", select(["wlan0", "wlan1"], "wlan0",
      {"wlan0": "192.168.52.50", "wlan1": "192.168.52.249"}, {"wlan0", "wlan1"}))
print("NO_ROUTE_UP_WLAN0", select(["wlan0", "wlan1"], "usb0",
      {"wlan0": "172.16.0.9"}, {"wlan0"}))
print("NONE", select([], "eth0", {}, set()))
PY
)
ck "when wlan1 carries the route, wlan1 is chosen (not wlan0 by alphabet)" \
   "ROUTED_WLAN1 ('wlan1', '192.168.52.249')" "$out"
ck "when wlan0 carries the route, wlan0 is chosen" \
   "ROUTED_WLAN0 ('wlan0', '192.168.52.50')" "$out"
ck "with no default route, an up adapter with an address is chosen" \
   "NO_ROUTE_UP_WLAN0 ('wlan0', '172.16.0.9')" "$out"
ck "no WiFi at all yields None (binding is skipped, fetch still works)" \
   "NONE None" "$out"

# cz-files must accept the same two-adapter board instead of refusing.
FILES_WEB="$REPO/stage2/06-cpz-features/files/cz-files-web.py"
grep -q 'def default_route_device' "$FILES_WEB" \
    && ok "cz-files-web resolves the routed interface too" \
    || bad "cz-files-web still refuses when two WiFi adapters exist"

echo
if [ "$fail" = 0 ]; then echo "USBWAN-METRIC OK"; else echo "USBWAN-METRIC PROBLEM"; exit 1; fi
