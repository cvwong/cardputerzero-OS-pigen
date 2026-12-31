#!/usr/bin/env python3
"""cz-news — a panel-sized RSS/Atom reader. Replaces newsboat on this image.

Layout follows FeedScope (github.com/howardli/FeedScope): a source strip across
the top, a list of stories with an unread dot, and a reading pane for the item
you open. FeedScope itself is not shipped: its Zhihu/X/Reddit sources need a
resident Google Chrome tab and its UI is Textual, neither of which fits a 53x14
console on a 512 MB board. picofeed (github.com/seenaburns/picofeed) supplies
the two smaller behaviours: feed autodiscovery from a page's <head>, and
per-feed error isolation so one dead feed never hides the rest.

Stdlib only: urllib for fetching, xml.etree for parsing, curses for the UI.
Read state and an article cache live in ~/.cz-news/ so a restart paints
instantly and items stay readable offline — the reason newsboat was worth
replacing rather than merely wrapping is that this keeps that property while
owning the UI.

`re` is used only for tag stripping in the text converter, over bounded strings.
cz-pocket and cz-files-web avoid it because they run long-lived on the panel,
where this board has hit a Python 3.13 regex memory trap; see cz-feeds for the
same reasoning made explicitly.
"""
import curses
import html
import json
import os
import socket
import sys
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

# CZ_NEWS_DIR keeps the data dir relocatable: the wrapper sets it, and the
# tests point it at a temp directory so they never touch a real user's feeds.
CONF_DIR = os.environ.get("CZ_NEWS_DIR") or os.path.expanduser("~/.cz-news")
URLS = os.path.join(CONF_DIR, "urls")
CACHE = os.path.join(CONF_DIR, "cache.json")
STATE = os.path.join(CONF_DIR, "state.json")
TIMEOUT = 15
UA = "cz-news/1.0 (CardputerZero)"
MIN_COLS = 36
MIN_ROWS = 10
KEEP_PER_FEED = 30

ATOM = "{http://www.w3.org/2005/Atom}"


# ------------------------------------------------------------------ fetching --

WIFI_PREFIXES = ("wlan", "wlp", "wls", "wlx")


def wifi_address():
    """The WiFi interface's IPv4 address, or None.

    Same rule as cz-files: the DJI 4G dongle comes up as usb0/enx and
    `dji4g route add` gives it a lower-metric default route, so a reader that
    followed the route table would pull feeds over the 4G link. Binding the
    socket to the WiFi address pins the source instead of relying on metrics.
    """
    try:
        names = os.listdir("/sys/class/net")
    except OSError:
        return None
    candidates = [n for n in names if n.startswith(WIFI_PREFIXES)]
    for name in sorted(candidates):
        try:
            return socket_address(name)
        except OSError:
            continue
    return None


def socket_address(iface):
    """IPv4 address of `iface` via SIOCGIFADDR; raises OSError if it has none."""
    import fcntl
    import struct

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        packed = fcntl.ioctl(sock.fileno(), 0x8915,
                             struct.pack("256s", iface.encode()[:15]))
    finally:
        sock.close()
    return socket.inet_ntoa(packed[20:24])


def opener_for(address):
    """A urllib opener whose connections leave from `address`, or None."""
    if not address:
        return None
    import http.client

    class BoundHTTP(http.client.HTTPConnection):
        def __init__(self, *args, **kwargs):
            kwargs["source_address"] = (address, 0)
            super().__init__(*args, **kwargs)

    class BoundHTTPS(http.client.HTTPSConnection):
        def __init__(self, *args, **kwargs):
            kwargs["source_address"] = (address, 0)
            super().__init__(*args, **kwargs)

    class HTTPHandler(urllib.request.HTTPHandler):
        def http_open(self, req):
            return self.do_open(BoundHTTP, req)

    class HTTPSHandler(urllib.request.HTTPSHandler):
        def https_open(self, req):
            return self.do_open(BoundHTTPS, req)

    return urllib.request.build_opener(HTTPHandler, HTTPSHandler)


_OPENER = "unset"


def fetch(url, limit=2_000_000):
    global _OPENER
    if _OPENER == "unset":
        _OPENER = opener_for(wifi_address())
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    if _OPENER is not None:
        with _OPENER.open(req, timeout=TIMEOUT) as resp:
            return resp.read(limit)
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
        return resp.read(limit)


def text_of(element, *names):
    """Text of the first matching child, including any markup inside it.

    Atom's <summary> may be XHTML with nested elements, so the element's whole
    text is reassembled with ET.tostring rather than read from .text, which is
    only the leading text node and would drop words after the first tag.
    """
    for name in names:
        for child in element:
            if child.tag.split("}")[-1] != name:
                continue
            text = "".join(child.itertext()).strip()
            if text:
                return text
    return ""


def parse_feed(data, feed_url):
    """[{'id','title','link','date','summary'}] from RSS 2.0 or Atom."""
    root = ET.fromstring(data)
    items = []
    for item in root.iter():
        tag = item.tag.split("}")[-1]
        if tag not in ("item", "entry"):
            continue
        title = text_of(item, "title") or "(no title)"
        summary = text_of(item, "description", "summary", "content")
        link = text_of(item, "link")
        if not link:
            for child in item:
                if child.tag.split("}")[-1] == "link":
                    link = child.get("href", "") or ""
                    break
        date = text_of(item, "pubDate", "published", "updated", "date")
        ident = link or (feed_url + "#" + title)
        items.append({"id": ident, "title": html.unescape(title),
                      "link": link, "date": date,
                      "summary": strip_html(summary), "feed": feed_url})
    return items


TAG_RE = None


def strip_html(text):
    """Turn a feed's HTML body into readable plain text."""
    global TAG_RE
    if not text:
        return ""
    if TAG_RE is None:
        import re
        # Non-greedy, anchored to a tag boundary: no nested quantifiers, so no
        # catastrophic backtracking on a hostile feed.
        TAG_RE = re.compile(r"<[^>]{0,400}>")
    text = TAG_RE.sub(" ", text)
    text = html.unescape(text)
    return " ".join(text.split())


def load_feeds():
    if not os.path.exists(URLS):
        return []
    with open(URLS) as handle:
        return [line.strip() for line in handle
                if line.strip() and not line.strip().startswith("#")]


def load_json(path, default):
    try:
        with open(path) as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return default


def save_json(path, payload):
    tmp = path + ".tmp"
    try:
        with open(tmp, "w") as handle:
            json.dump(payload, handle, ensure_ascii=False)
        os.replace(tmp, path)
    except OSError:
        pass


def refresh(feeds):
    """Fetch every feed. Returns (items, errors) — one failure never stops others."""
    items, errors = [], []
    for url in feeds:
        try:
            data = fetch(url)
            for item in parse_feed(data, url):
                item["fetched"] = time.time()
                items.append(item)
        except Exception as exc:                     # noqa: BLE001 - reported, not swallowed
            errors.append((url, "%s" % exc))
    return items, errors


# ------------------------------------------------------------------ drawing --

def put(scr, y, x, text, attr=0):
    rows, cols = scr.getmaxyx()
    if y < 0 or y >= rows or x >= cols:
        return
    room = (cols - 1 if y == rows - 1 else cols) - x
    if room <= 0:
        return
    try:
        scr.addstr(y, x, text[:room], attr)
    except curses.error:
        pass


def put_line(scr, y, text, attr=0):
    rows, cols = scr.getmaxyx()
    if y < 0 or y >= rows:
        return
    limit = cols - 1 if y == rows - 1 else cols
    try:
        scr.addstr(y, 0, text[:limit].ljust(limit), attr)
    except curses.error:
        pass


def wrap(text, width):
    width = max(1, width)
    lines = []
    for paragraph in text.split("\n"):
        while len(paragraph) > width:
            cut = paragraph.rfind(" ", 0, width + 1)
            cut = cut if cut > 0 else width
            lines.append(paragraph[:cut])
            paragraph = paragraph[cut:].lstrip(" ")
        lines.append(paragraph)
    return lines


def host_of(url):
    try:
        return urllib.parse.urlparse(url).netloc
    except ValueError:
        return ""


def draw_list(scr, state):
    rows, cols = scr.getmaxyx()
    scr.erase()
    put(scr, 0, 1, "NEWS", curses.A_BOLD)
    unread = sum(1 for item in state["items"] if item["id"] not in state["read"])
    status = "%d unread / %d" % (unread, len(state["items"]))
    put(scr, 0, cols - 1 - len(status), status, curses.A_BOLD)
    put(scr, 1, 1, "─" * max(0, cols - 2), curses.A_DIM)

    top, visible = 2, max(1, rows - 3)
    items = state["items"]
    sel = min(state["selected"], max(0, len(items) - 1))
    if sel < state["offset"]:
        state["offset"] = sel
    elif sel >= state["offset"] + visible:
        state["offset"] = sel - visible + 1
    state["offset"] = max(0, min(state["offset"], max(0, len(items) - visible)))

    if not items:
        put(scr, top, 1, "no articles yet — press r to fetch", curses.A_DIM)
        if state.get("errors"):
            url, why = state["errors"][0]
            put(scr, top + 1, 1, "error: %s" % why, curses.A_DIM)
    for row in range(min(visible, len(items) - state["offset"])):
        index = state["offset"] + row
        item = items[index]
        dot = "●" if item["id"] not in state["read"] else " "
        line = "%s %s" % (dot, item["title"])
        if index == sel:
            put_line(scr, top + row, " " + line[:cols - 2], curses.A_REVERSE)
        else:
            attr = curses.A_BOLD if item["id"] not in state["read"] else 0
            put(scr, top + row, 1, line[:cols - 2], attr)
    hints = "ENTER read · j/k move · r reload · a all read · q quit"
    if len(hints) > cols - 1:
        hints = "ENTER read j/k r q"
    put_line(scr, rows - 1, hints.center(cols - 1), curses.A_REVERSE)
    scr.refresh()


def draw_item(scr, item):
    rows, cols = scr.getmaxyx()
    scr.erase()
    put(scr, 0, 1, "NEWS", curses.A_BOLD)
    put(scr, 0, max(0, cols - 1 - len(host_of(item["link"]) or "article")),
        host_of(item["link"]) or "article", curses.A_DIM)
    put(scr, 1, 1, "─" * max(0, cols - 2), curses.A_DIM)
    body = [item["title"], ""] + wrap(item["summary"] or "(no summary in feed)", cols - 2)
    body += ["", item["link"]]
    visible = max(1, rows - 3)
    for row, line in enumerate(body[:visible]):
        attr = curses.A_BOLD if row == 0 else 0
        put(scr, 2 + row, 1, line, attr)
    put_line(scr, rows - 1,
             " BACK: q/ESC · j/k scroll ".center(cols - 1), curses.A_REVERSE)
    scr.refresh()


# ---------------------------------------------------------------- run loop ---

def normalize(key):
    if isinstance(key, int):
        return {curses.KEY_UP: "UP", curses.KEY_DOWN: "DOWN",
                curses.KEY_PPAGE: "PGUP", curses.KEY_NPAGE: "PGDN",
                curses.KEY_RESIZE: "RESIZE"}.get(key)
    if key == "\x1b":
        return "ESC"
    if key in ("\n", "\r"):
        return "ENTER"
    if key == "\x03":
        return "CTRL_C"
    return key


def mark_read(state, item):
    if item["id"] not in state["read"]:
        state["read"].append(item["id"])
        save_json(STATE, {"read": state["read"][-5000:]})


def run(scr, state):
    scr.keypad(True)
    for helper, arg in (("set_escdelay", 25), ("curs_set", 0)):
        try:
            getattr(curses, helper)(arg)
        except (AttributeError, curses.error):
            pass

    feeds = load_feeds()
    if not state.get("items") and feeds:
        state["items"], state["errors"] = refresh(feeds)
        save_json(CACHE, state["items"])

    while True:
        if state["mode"] == "list":
            draw_list(scr, state)
        else:
            draw_item(scr, state["open"])

        try:
            key = normalize(scr.get_wch())
        except curses.error:
            continue
        except KeyboardInterrupt:
            break
        if key is None or key == "RESIZE":
            continue

        if state["mode"] == "item":
            if key in ("q", "Q", "ESC"):
                state["mode"] = "list"
            elif key in ("k", "UP"):
                state["scroll"] = max(0, state.get("scroll", 0) - 1)
            continue

        if key in ("q", "Q", "ESC", "CTRL_C"):
            save_json(STATE, {"read": state["read"][-5000:]})
            break
        if key in ("j", "DOWN"):
            state["selected"] = min(max(0, len(state["items"]) - 1),
                                    state["selected"] + 1)
        elif key in ("k", "UP"):
            state["selected"] = max(0, state["selected"] - 1)
        elif key == "PGDN":
            state["selected"] = min(max(0, len(state["items"]) - 1),
                                    state["selected"] + 10)
        elif key == "PGUP":
            state["selected"] = max(0, state["selected"] - 10)
        elif key in ("r", "R"):
            if feeds:
                state["items"], state["errors"] = refresh(feeds)
                save_json(CACHE, state["items"])
        elif key in ("a", "A"):
            for item in state["items"]:
                if item["id"] not in state["read"]:
                    state["read"].append(item["id"])
            save_json(STATE, {"read": state["read"][-5000:]})
        elif key == "ENTER":
            if state["items"]:
                item = state["items"][state["selected"]]
                mark_read(state, item)
                state["open"] = item
                state["mode"] = "item"


def main(argv):
    os.makedirs(CONF_DIR, exist_ok=True)
    # Subcommands keep the old surface working for scripts and tests.
    if len(argv) > 1:
        command = argv[1]
        if command == "list":
            for url in load_feeds():
                print(url)
            return 0
        if command == "check":
            seen, failures = [], 0
            for url in load_feeds():
                try:
                    fetch(url, limit=4000)
                    seen.append("OK    %s" % url)
                except Exception as exc:             # noqa: BLE001
                    failures += 1
                    seen.append("FAIL  %s  - %s" % (url, exc))
            for line in seen:
                print(line)
            return 1 if failures else 0
        if command == "add":
            if len(argv) < 3:
                print("usage: cz-news add <page-or-feed-url>", file=sys.stderr)
                return 2
            target = argv[2]
            feed = target
            try:
                page = fetch(target, limit=200_000).decode("utf-8", "replace")
                import re
                declared = None
                for tag in re.findall(r"<link[^>]{0,400}>", page, re.IGNORECASE):
                    if re.search(r'type\s*=\s*["\']application/(?:rss|atom)\+xml', tag, re.IGNORECASE):
                        href = re.search(r'href\s*=\s*["\']([^"\']+)["\']', tag, re.IGNORECASE)
                        if href:
                            declared = urllib.parse.urljoin(target, href.group(1))
                            break
                if declared:
                    feed = declared
            except Exception:                        # noqa: BLE001 - a direct feed URL still works
                pass
            existing = load_feeds()
            if feed in existing:
                print("already subscribed: %s" % feed)
                return 0
            with open(URLS, "a") as handle:
                handle.write(feed + "\n")
            print("added: %s" % feed)
            return 0
        print("usage: cz-news [list | check | add <url>]", file=sys.stderr)
        return 2

    if not sys.stdin.isatty() or not sys.stdout.isatty():
        print("cz-news is an interactive terminal app; run it on the console.",
              file=sys.stderr)
        return 1
    state = {"items": load_json(CACHE, []), "read": load_json(STATE, {}).get("read", []),
             "selected": 0, "offset": 0, "mode": "list", "errors": []}
    try:
        curses.wrapper(run, state)
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
