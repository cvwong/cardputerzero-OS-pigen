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
FEED_META = os.path.join(CONF_DIR, "feeds.json")
STARRED = os.path.join(CONF_DIR, "starred.json")
TIMEOUT = 15
UA = "cz-news/1.0 (CardputerZero)"
MIN_COLS = 36
MIN_ROWS = 10
KEEP_PER_FEED = 30

ATOM = "{http://www.w3.org/2005/Atom}"


# ------------------------------------------------------------------ fetching --

WIFI_PREFIXES = ("wlan", "wlp", "wls", "wlx")


def default_route_device():
    """Interface of the lowest-metric default route, or None.

    /proc/net/route is readable without privileges. Entries are hex; destination
    00000000 is the default route, and metric is the last field.
    """
    best, best_metric = None, None
    try:
        with open("/proc/net/route") as handle:
            next(handle, None)
            for line in handle:
                fields = line.split()
                if len(fields) < 8 or fields[1] != "00000000":
                    continue
                try:
                    metric = int(fields[7])
                except ValueError:
                    continue
                if best_metric is None or metric < best_metric:
                    best, best_metric = fields[0], metric
    except OSError:
        return None
    return best


def wifi_address():
    """The IPv4 address of the WiFi interface to bind to, or None.

    The DJI 4G dongle comes up as usb0/enx and can hold a default route, so the
    source address is pinned rather than left to the route table (same rule as
    cz-files). Which WiFi interface matters on this board: it carries two
    (wlan0 and wlan1), and only one is normally associated.

    Order of preference, so a disconnected adapter is never chosen just because
    its name sorts first:
      1. the WiFi interface holding the default route — the one traffic uses;
      2. otherwise any WiFi interface with an address that is up;
      3. otherwise any WiFi interface with an address.
    Returns (name, address) or None; the name is used in the log line.
    """
    try:
        names = sorted(os.listdir("/sys/class/net"))
    except OSError:
        return None
    wifi = [n for n in names if n.startswith(WIFI_PREFIXES)]

    def address_of(name):
        try:
            return socket_address(name)
        except OSError:
            return None

    def is_up(name):
        try:
            with open("/sys/class/net/%s/operstate" % name) as handle:
                return handle.read().strip() == "up"
        except OSError:
            return False

    routed = default_route_device()
    if routed in wifi:
        addr = address_of(routed)
        if addr:
            return routed, addr
    for name in wifi:
        addr = address_of(name)
        if addr and is_up(name):
            return name, addr
    for name in wifi:
        addr = address_of(name)
        if addr:
            return name, addr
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
_WIFI_NAME = None


def fetch(url, limit=2_000_000):
    global _OPENER, _WIFI_NAME
    if _OPENER == "unset":
        found = wifi_address()
        if found:
            _WIFI_NAME, address = found
            _OPENER = opener_for(address)
        else:
            _OPENER = None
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
    """(items, feed_title) from RSS/Atom.

    The two are returned together because a feed with no items still carries
    the publication's name, and the caller needs it either way.
    """
    root = ET.fromstring(data)
    # The channel/feed element carries the publication's own name. Storing it
    # lets the list say "LWN.net" instead of a URL, which is what makes a feed
    # list readable on a 53-column panel - the idea comes from
    # dlo/PythonistaRSSReader, which records feed['feed']['title'] on subscribe.
    feed_title = ""
    # RSS nests the publication under <channel>; Atom's root element IS <feed>.
    # Checking only root's children missed Atom entirely - the title sat one
    # level up and every Atom feed showed no name.
    containers = []
    if root.tag.split("}")[-1] in ("channel", "feed"):
        containers.append(root)
    containers.extend(c for c in root
                      if c.tag.split("}")[-1] in ("channel", "feed"))
    for container in containers:
        for node in container:
            if node.tag.split("}")[-1] == "title":
                feed_title = "".join(node.itertext()).strip()
                break
        if feed_title:
            break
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
                      "summary": strip_html(summary), "feed": feed_url,
                      "feed_title": html.unescape(feed_title),
                      "day": day_of(date)})
    # An empty feed has no item to carry the name, so the title would be lost
    # and the Sources screen would show the bare host for ever. A title-only
    # container is therefore reported separately.
    return items, html.unescape(feed_title)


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


def day_of(date_text):
    """'YYYY-MM-DD' from a feed date, or '' when it cannot be read.

    Feeds disagree on the format (RFC 822 for RSS, RFC 3339 for Atom), so this
    takes the leading ISO date when it is there and otherwise looks for the
    common 'DD Mon YYYY' shape. A date it cannot parse yields '' and the item
    simply sorts under no heading.
    """
    raw = (date_text or "").strip()
    if len(raw) >= 10 and raw[4] == "-" and raw[7] == "-" and raw[:4].isdigit():
        return raw[:10]
    # RFC 822: 'Wed, 30 Dec 2026 10:00:00 +0000'
    months = {"jan": "01", "feb": "02", "mar": "03", "apr": "04", "may": "05",
              "jun": "06", "jul": "07", "aug": "08", "sep": "09", "oct": "10",
              "nov": "11", "dec": "12"}
    parts = raw.replace(",", " ").split()
    for i in range(len(parts) - 2):
        day, month, year = parts[i], parts[i + 1].lower(), parts[i + 2]
        if day.isdigit() and month[:3] in months and year[:4].isdigit():
            return "%s-%s-%02d" % (year[:4], months[month[:3]], int(day))
    return ""


def load_feeds():
    if not os.path.exists(URLS):
        return []
    with open(URLS) as handle:
        return [line.strip() for line in handle
                if line.strip() and not line.strip().startswith("#")]


def save_feeds(feeds):
    """Rewrite the subscription file atomically, keeping comments above.

    The whole file is rewritten rather than a line deleted in place, so a
    failure part-way cannot leave a half-written list: the temp file is
    replaced only once every line is on disk. Comment lines the wrapper or a
    user added are preserved, because dropping them would quietly undo an
    edit made outside this app.
    """
    kept = []
    if os.path.exists(URLS):
        with open(URLS) as handle:
            kept = [line for line in handle
                    if line.strip() and line.strip().startswith("#")]
    tmp = URLS + ".tmp"
    with open(tmp, "w") as handle:
        for line in kept:
            handle.write(line if line.endswith("\n") else line + "\n")
        for url in feeds:
            handle.write(url + "\n")
    os.replace(tmp, URLS)


def discover_feed(url):
    """Turn a pasted URL into a feed URL, resolving a homepage's <link>.

    Split out of the `add` subcommand so the panel's Sources screen subscribes
    through exactly the same rule the command line does - the subcommand used
    to own this code, which is why there was no way to add a feed from the
    device. The narrow <link> regex is picofeed's approach (see cz-feeds); it
    runs over one bounded document at subscribe time, not in the draw loop.
    """
    import re
    page = fetch(url, limit=200_000).decode("utf-8", "replace")
    for tag in re.findall(r"<link[^>]{0,400}>", page, re.IGNORECASE):
        if re.search(r'type\s*=\s*["\']application/(?:rss|atom)\+xml', tag, re.IGNORECASE):
            href = re.search(r'href\s*=\s*["\']([^"\']+)["\']', tag, re.IGNORECASE)
            if href:
                return urllib.parse.urljoin(url, href.group(1))
    return url


def subscribe(state, target):
    """Add a feed. Returns (url, error) - error is None on success.

    A URL that already is a feed fails discovery (there are no <link> tags to
    find) and is taken as-is, which is what makes pasting a feed URL directly
    work. One fetch then seeds the cache and records the feed's title, so the
    list names the publication immediately instead of showing a bare host.
    """
    feed = target
    try:
        feed = discover_feed(target)
    except Exception:                                # noqa: BLE001 - direct feed URL still works
        feed = target
    if feed in load_feeds():
        return feed, "already subscribed"
    try:
        data = fetch(feed)
    except Exception as exc:                         # noqa: BLE001 - reported to the prompt
        return feed, "%s" % exc
    items, title = parse_feed(data, feed)
    if not title:
        # An HTML page parses as no feed at all: ElementTree may still build a
        # tree from it, but there is no channel and no title. Refusing here is
        # what stops a homepage with no <link> today from being subscribed as
        # if it were a feed, which would add a dead row to the list.
        return feed, "no RSS/Atom feed found"
    save_feeds(load_feeds() + [feed])
    meta = load_json(FEED_META, {})
    meta[feed] = title
    save_json(FEED_META, meta)
    for item in items:
        item["fetched"] = time.time()
    state["items"] = sorted(state["items"] + items,
                            key=lambda i: (i.get("day") or "", i.get("date") or ""),
                            reverse=True)
    save_json(CACHE, state["items"])
    return feed, None


def unsubscribe(state, feed):
    """Drop a subscription and its articles from this device.

    The cache must go too: the list is drawn from cached items, so removing
    only the URL would leave the feed's stories on screen for ever with no
    subscription behind them. Stars survive, because a starred item is stored
    as a whole item in its own file and was kept deliberately.
    """
    save_feeds([url for url in load_feeds() if url != feed])
    state["items"] = [item for item in state.get("items", [])
                      if item.get("feed") != feed]
    save_json(CACHE, state["items"])
    meta = load_json(FEED_META, {})
    if feed in meta:
        del meta[feed]
        save_json(FEED_META, meta)
    state["selected"] = 0
    state["offset"] = 0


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
    """Fetch every feed. Returns (items, errors) — one failure never stops others.

    Items are sorted newest day first, which is what makes the date headings in
    the list meaningful: without the sort, headings would appear wherever a
    feed happened to fall in the loop.
    """
    items, errors = [], []
    meta = load_json(FEED_META, {})
    for url in feeds:
        try:
            data = fetch(url)
            parsed, title = parse_feed(data, url)
            if title:
                meta[url] = title
            for item in parsed:
                item["fetched"] = time.time()
                items.append(item)
        except Exception as exc:                     # noqa: BLE001 - reported, not swallowed
            errors.append((url, "%s" % exc))
    save_json(FEED_META, meta)
    items.sort(key=lambda i: (i.get("day") or "", i.get("date") or ""), reverse=True)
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


def visible_items(state):
    """Items matching the current query, in stored order.

    Search matches the title, the feed name and the cached body, so "lwn"
    finds that feed's stories and "kernel" finds them by content. Case
    insensitive. In the starred view the same filtering applies to the saved
    items, so a saved list can be searched too.
    """
    if state.get("view") == "starred":
        items = list(state.get("starred", []))
    else:
        items = state.get("items", [])
    query = (state.get("query") or "").strip().lower()
    if not query:
        return items
    matches = []
    for item in items:
        haystack = " ".join((
            item.get("title", ""),
            item.get("feed_title", ""),
            host_of(item.get("feed", "")),
            item.get("summary", ""),
        )).lower()
        if query in haystack:
            matches.append(item)
    return matches


def _day_label(day):
    """'2026-12-30' -> 'Wed 30 Dec'. Falls back to the raw key."""
    try:
        parsed = time.strptime(day, "%Y-%m-%d")
        return time.strftime("%a %d %b", parsed)
    except ValueError:
        return day


def host_of(url):
    try:
        return urllib.parse.urlparse(url).netloc
    except ValueError:
        return ""


def feed_rows(state):
    """[(url, title, unread)] for each subscription, in file order.

    Unread is counted from the cache so the screen answers "which of my feeds
    has something new" rather than just listing URLs; a feed whose items are
    not cached yet shows 0, which is accurate until the next fetch.
    """
    rows = []
    meta = load_json(FEED_META, {})
    remaining = list(state.get("items", []))
    for url in load_feeds():
        unread = sum(1 for item in remaining
                     if item.get("feed") == url and item["id"] not in state["read"])
        rows.append((url, meta.get(url) or host_of(url) or url, unread))
    return rows


def draw_sources(scr, state):
    rows, cols = scr.getmaxyx()
    scr.erase()
    feeds = feed_rows(state)
    put(scr, 0, 1, "SOURCES", curses.A_BOLD)
    status = "%d feed%s" % (len(feeds), "" if len(feeds) == 1 else "s")
    put(scr, 0, cols - 1 - len(status), status, curses.A_BOLD)
    put(scr, 1, 1, "─" * max(0, cols - 2), curses.A_DIM)

    top, visible = 2, max(1, rows - 3)
    sel = min(state.get("source_selected", 0), max(0, len(feeds) - 1))
    offset = state.get("source_offset", 0)
    if sel < offset:
        offset = sel
    elif sel >= offset + visible:
        offset = sel - visible + 1
    state["source_offset"] = max(0, min(offset, max(0, len(feeds) - visible)))
    state["source_selected"] = sel

    if not feeds:
        put(scr, top, 1, "no subscriptions — press a to add one", curses.A_DIM)
    count_w = 3
    room = max(1, cols - 3 - count_w)
    for index in range(state["source_offset"],
                       min(len(feeds), state["source_offset"] + visible)):
        url, title, unread = feeds[index]
        row = top + index - state["source_offset"]
        dot = "● " if unread else "  "
        head = (dot + title)[:room].ljust(room)
        tail = ("%d" % unread if unread else "").rjust(count_w)
        text = head + tail
        if index == sel:
            put_line(scr, row, " " + text[:cols - 2], curses.A_REVERSE)
        else:
            put(scr, row, 1, head, curses.A_BOLD if unread else 0)
            put(scr, row, 1 + room, tail, curses.A_DIM)

    if state.get("prompt") == "url":
        # Scrolled to the tail: a long feed URL is only useful if the part you
        # just typed is what you can see.
        typed = state.get("source_url", "")
        tail = "add: " + typed + "_"
        put_line(scr, rows - 1, tail[-(cols - 1):], curses.A_REVERSE)
    elif state.get("confirm") == "remove":
        feed = feeds[sel][1] if feeds else ""
        put_line(scr, rows - 1,
                 ("remove %s? ENTER yes ESC no" % feed)[:cols - 1], curses.A_REVERSE)
    elif state.get("source_message"):
        put_line(scr, rows - 1, state["source_message"][:cols - 1], curses.A_REVERSE)
    else:
        hints = "a=add d=remove 0=back"
        put_line(scr, rows - 1, hints.center(cols - 1), curses.A_REVERSE)
    scr.refresh()


def draw_list(scr, state):
    rows, cols = scr.getmaxyx()
    scr.erase()
    items = visible_items(state)
    query = (state.get("query") or "").strip()
    put(scr, 0, 1, "NEWS", curses.A_BOLD)
    if query:
        # The query replaces the unread count: while filtering, "how many match"
        # is the number the reader wants, and both cannot fit a 53-column row
        # alongside the title.
        put(scr, 0, cols - 1 - len("/" + query), "/" + query, curses.A_BOLD)
    elif state.get("view") == "starred":
        put(scr, 0, cols - 1 - len("★ starred"), "★ starred", curses.A_BOLD)
    else:
        unread = sum(1 for item in items if item["id"] not in state["read"])
        status = "%d unread / %d" % (unread, len(items))
        put(scr, 0, cols - 1 - len(status), status, curses.A_BOLD)
    put(scr, 1, 1, "─" * max(0, cols - 2), curses.A_DIM)

    top, visible = 2, max(1, rows - 3)
    sel = min(state["selected"], max(0, len(items) - 1))
    if sel < state["offset"]:
        state["offset"] = sel
    elif sel >= state["offset"] + visible:
        state["offset"] = sel - visible + 1
    state["offset"] = max(0, min(state["offset"], max(0, len(items) - visible)))

    if not items:
        if state.get("view") == "starred" and not query:
            put(scr, top, 1, "nothing starred yet — press s on an item", curses.A_DIM)
        elif query:
            put(scr, top, 1, "nothing matches /%s" % query[:cols - 18], curses.A_DIM)
        else:
            put(scr, top, 1, "no articles yet — press r to fetch", curses.A_DIM)
        if state.get("errors") and not query:
            url, why = state["errors"][0]
            put(scr, top + 1, 1, "error: %s" % why, curses.A_DIM)
    # A heading whenever the day changes. Items are sorted by day, so one pass
    # is enough; the heading costs a row only where the date actually changes.
    last_day = None
    row = 0
    for index in range(state["offset"], min(len(items), state["offset"] + visible)):
        item = items[index]
        day = item.get("day") or ""
        if day and day != last_day and row < visible:
            heading = _day_label(day)
            put(scr, top + row, 1, heading, curses.A_DIM)
            row += 1
            last_day = day
        if row >= visible:
            break
        dot = "●" if item["id"] not in state["read"] else " "
        star = "★" if is_starred(state, item) else " "
        feed = item.get("feed_title") or host_of(item["feed"])
        prefix = "%s%s " % (dot, star)
        line = "%s%s  · %s" % (prefix, item["title"], feed) if feed else "%s%s" % (prefix, item["title"])
        if index == sel:
            put_line(scr, top + row, " " + line[:cols - 2], curses.A_REVERSE)
        else:
            attr = curses.A_BOLD if item["id"] not in state["read"] else 0
            put(scr, top + row, 1, line[:cols - 2], attr)
        row += 1
    if state.get("prompt") == "search":
        prompt = "/" + state.get("query", "")
        put_line(scr, rows - 1, (prompt + "_")[:cols - 1], curses.A_REVERSE)
    else:
        hints = "ENTER read · s star · f feeds · / search · q quit"
        if len(hints) > cols - 1:
            hints = "ENTER s star f feeds / q"
        put_line(scr, rows - 1, hints.center(cols - 1), curses.A_REVERSE)
    scr.refresh()


def draw_item(scr, item, starred=False):
    rows, cols = scr.getmaxyx()
    scr.erase()
    put(scr, 0, 1, "NEWS" + (" ★" if starred else ""), curses.A_BOLD)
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
             " BACK: q/ESC · s star · j/k scroll ".center(cols - 1),
             curses.A_REVERSE)
    scr.refresh()


# ---------------------------------------------------------------- run loop ---

def read_key(scr):
    """Read one normalized key, assembling function-key sequences by hand.

    curses.get_wch() returns a lone '\x1b' for a function key and swallows the
    rest of the sequence, so F3 cannot be detected from its return value. Here
    an ESC is followed by a short non-blocking read of the bytes curses left in
    the input queue: '[[C' on the Linux console (F1=[[A, F2=[[B, F3=[[C) and
    '[13~' on an xterm both name F3. A bare ESC, with nothing behind it, stays
    ESC - which is what the search prompt and the quit path expect.
    """
    try:
        key = scr.get_wch()
    except curses.error:
        return None
    if not (isinstance(key, str) and key == "\x1b"):
        return normalize(key)
    follow = ""
    try:
        scr.nodelay(True)
        # Two forms matter: '[[C' and '[13~'. Read at most four trailing bytes,
        # stopping as soon as one of them is complete.
        while len(follow) < 4:
            try:
                nxt = scr.get_wch()
            except curses.error:
                break
            if not isinstance(nxt, str):
                break
            follow += nxt
            # Stop as soon as the bytes read so far form one of the forms; the
            # loop bound of four covers '[[C' and '[13~' both.
            if follow in F3_SEQUENCES:
                break
    finally:
        scr.nodelay(False)
    if follow.startswith("[[C") or follow.startswith("[13~"):
        return "F3"
    return "ESC"


F3_SEQUENCES = ("[[C", "[13~")


def normalize(key):
    if isinstance(key, int):
        return {curses.KEY_UP: "UP", curses.KEY_DOWN: "DOWN",
                curses.KEY_PPAGE: "PGUP", curses.KEY_NPAGE: "PGDN",
                curses.KEY_BACKSPACE: "BACKSPACE",
                curses.KEY_DC: "DELETE",
                curses.KEY_RESIZE: "RESIZE"}.get(key)
    if key == "\x1b":
        return "ESC"
    if key in ("\n", "\r"):
        return "ENTER"
    if key in ("\x7f", "\x08"):
        # The panel's Backspace/Delete key arrives as DEL (0x7f) on a console
        # and as BS (0x08) from some terminals. Neither is printable, so without
        # these two lines they fell through the prompt's isprintable() check and
        # were silently dropped: the search query could be typed but not edited.
        return "BACKSPACE"
    if key == "\x03":
        return "CTRL_C"
    return key


def toggle_star(state, item):
    """Star or unstar, returning the new state. Persists immediately.

    The starred set stores whole items, not just ids: the point of starring is
    to keep something readable after it falls off the feed's 30-item window,
    which is also why the cache does not carry them (dlo/PythonistaRSSReader
    stores feeds the same way, in its own table).
    """
    ids = [entry["id"] for entry in state["starred"]]
    if item["id"] in ids:
        state["starred"] = [e for e in state["starred"] if e["id"] != item["id"]]
    else:
        state["starred"] = state["starred"] + [item]
    save_json(STARRED, state["starred"][-200:])
    return state["starred"]


def is_starred(state, item):
    return any(entry["id"] == item["id"] for entry in state.get("starred", []))


def mark_read(state, item):
    if item["id"] not in state["read"]:
        state["read"].append(item["id"])
        save_json(STATE, {"read": state["read"][-5000:]})


def sources_key(scr, state, key):
    """Handle one key on the Sources screen.

    Split out of run() so the add/remove flow can be driven directly by the
    tests: the screen's behaviour is here, not inside the loop that needs a
    real terminal.
    """
    feeds = feed_rows(state)

    if state.get("prompt") == "url":
        # ENTER hands the URL to a blocking resolve; the footer says so before
        # the fetch starts, because a dead host can hold the panel for the
        # whole 15 s timeout.
        if key in ("ESC", "CTRL_C"):
            state["prompt"] = None
            state["source_url"] = ""
            state["source_message"] = "add cancelled"
        elif key == "ENTER":
            target = (state.get("source_url") or "").strip()
            state["prompt"] = None
            state["source_url"] = ""
            if not target:
                state["source_message"] = "no URL entered"
                return
            state["source_message"] = "resolving…"
            if scr is not None:
                # Paint the footer before the blocking fetch so the panel is
                # not silent for the whole timeout. The tests pass None here.
                draw_sources(scr, state)
            if "://" not in target:
                target = "https://" + target
            feed, error = subscribe(state, target)
            if error == "already subscribed":
                state["source_message"] = "already subscribed"
            elif error:
                state["source_message"] = "failed: %s" % error
            else:
                state["source_message"] = "added %s" % (feed_rows(state)[-1][1]
                                                        if feed_rows(state) else feed)
        elif key == "BACKSPACE":
            state["source_url"] = state.get("source_url", "")[:-1]
        elif len(key) == 1 and key.isprintable():
            state["source_url"] = state.get("source_url", "") + key
        return

    if state.get("confirm") == "remove":
        if key == "ENTER" and feeds:
            url = feeds[state.get("source_selected", 0)][0]
            title = feeds[state.get("source_selected", 0)][1]
            unsubscribe(state, url)
            state["confirm"] = None
            state["source_message"] = "removed %s" % title
        elif key in ("ESC", "CTRL_C", "0"):
            state["confirm"] = None
            state["source_message"] = "kept"
        return

    if key in ("ESC", "0", "CTRL_C", "q", "Q"):
        state["mode"] = "list"
        state["source_message"] = ""
        state["selected"] = 0
        state["offset"] = 0
        return
    if key in ("j", "DOWN"):
        state["source_selected"] = min(max(0, len(feeds) - 1),
                                       state.get("source_selected", 0) + 1)
        state["source_message"] = ""
    elif key in ("k", "UP"):
        state["source_selected"] = max(0, state.get("source_selected", 0) - 1)
        state["source_message"] = ""
    elif key in ("a", "A"):
        state["prompt"] = "url"
        state["source_url"] = ""
        state["source_message"] = ""
    elif key in ("d", "D"):
        if feeds:
            state["confirm"] = "remove"
        else:
            state["source_message"] = "nothing to remove"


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
        if state["mode"] == "sources":
            draw_sources(scr, state)
        elif state["mode"] == "list":
            draw_list(scr, state)
        else:
            draw_item(scr, state["open"], is_starred(state, state["open"]))

        try:
            key = read_key(scr)
        except KeyboardInterrupt:
            break
        if key is None or key == "RESIZE":
            continue

        # The Sources screen owns every key while it is open, so handling it
        # here - before the prompt and item branches - keeps add/remove from
        # leaking into the story list's bindings (d is unused there, but a is
        # mark-all-read).
        if state["mode"] == "sources":
            sources_key(scr, state, key)
            continue

        # While the search prompt is open every key edits the query; the list
        # behind it re-filters as you type, so the result is visible immediately.
        if state.get("prompt") == "search":
            if key in ("ESC", "CTRL_C"):
                # ESC clears the query and leaves the full list: exiting the
                # prompt with results still filtered would be a silent trap.
                state["prompt"] = None
                state["query"] = ""
                state["selected"] = 0
                state["offset"] = 0
            elif key == "ENTER":
                state["prompt"] = None
                state["selected"] = 0
                state["offset"] = 0
            elif key == "BACKSPACE":
                state["query"] = state["query"][:-1]
                state["selected"] = 0
                state["offset"] = 0
            elif key == "/" and not state["query"]:
                # A second '/' on an empty prompt is just the prompt being
                # reopened, not a character: typing it inserted a literal slash
                # into the query, so the header showed "//" and the filter
                # matched nothing. Once a query exists, '/' is a normal
                # character (paths and URLs are legitimate searches).
                continue
            elif len(key) == 1 and key.isprintable():
                state["query"] = state["query"] + key
                state["selected"] = 0
                state["offset"] = 0
            continue

        if state["mode"] == "item":
            if key in ("q", "Q", "ESC"):
                state["mode"] = "list"
            elif key == "s":
                # Starring while reading is the natural moment: you have just
                # decided the article is worth keeping.
                toggle_star(state, state["open"])
            elif key in ("k", "UP"):
                state["scroll"] = max(0, state.get("scroll", 0) - 1)
            continue

        if key in ("q", "Q", "CTRL_C"):
            save_json(STATE, {"read": state["read"][-5000:]})
            break
        if key == "ESC":
            # ESC outside the prompt clears any active filter before quitting,
            # so a filtered list can be escaped without leaving the reader.
            if state.get("query"):
                state["query"] = ""
                state["selected"] = 0
                state["offset"] = 0
            else:
                save_json(STATE, {"read": state["read"][-5000:]})
                break
            continue
        if key == "s":
            shown_now = visible_items(state)
            if shown_now:
                toggle_star(state, shown_now[state["selected"]])
            continue
        if key == "F3":
            state["view"] = "list" if state.get("view") == "starred" else "starred"
            state["selected"] = 0
            state["offset"] = 0
            state["query"] = ""
            continue
        if key == "/":
            state["prompt"] = "search"
            state["selected"] = 0
            state["offset"] = 0
            continue
        if key in ("f", "F"):
            state["mode"] = "sources"
            state["source_selected"] = 0
            state["source_offset"] = 0
            state["source_message"] = ""
            state["confirm"] = None
            continue
        shown = visible_items(state)
        if key in ("j", "DOWN"):
            state["selected"] = min(max(0, len(shown) - 1), state["selected"] + 1)
        elif key in ("k", "UP"):
            state["selected"] = max(0, state["selected"] - 1)
        elif key == "PGDN":
            state["selected"] = min(max(0, len(shown) - 1), state["selected"] + 10)
        elif key == "PGUP":
            state["selected"] = max(0, state["selected"] - 10)
        elif key in ("r", "R"):
            # Read the file again rather than the list captured at startup: a
            # subscription added on the Sources screen is in urls immediately,
            # so r must fetch it without restarting the reader.
            subs = load_feeds()
            if subs:
                state["items"], state["errors"] = refresh(subs)
                save_json(CACHE, state["items"])
        elif key in ("a", "A"):
            for item in state["items"]:
                if item["id"] not in state["read"]:
                    state["read"].append(item["id"])
            save_json(STATE, {"read": state["read"][-5000:]})
        elif key == "ENTER":
            if shown:
                item = shown[state["selected"]]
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
            state = {"items": load_json(CACHE, [])}
            feed, error = subscribe(state, argv[2])
            if error == "already subscribed":
                print("already subscribed: %s" % feed)
                return 0
            if error:
                print("cannot add %s  -  %s" % (feed, error), file=sys.stderr)
                return 1
            print("added: %s" % feed)
            return 0
        if command == "remove":
            if len(argv) < 3:
                print("usage: cz-news remove <feed-url>", file=sys.stderr)
                return 2
            if argv[2] not in load_feeds():
                print("not subscribed: %s" % argv[2], file=sys.stderr)
                return 1
            unsubscribe({"items": load_json(CACHE, [])}, argv[2])
            print("removed: %s" % argv[2])
            return 0
        print("usage: cz-news [list | check | add <url> | remove <url>]", file=sys.stderr)
        return 2

    if not sys.stdin.isatty() or not sys.stdout.isatty():
        print("cz-news is an interactive terminal app; run it on the console.",
              file=sys.stderr)
        return 1
    state = {"items": load_json(CACHE, []), "read": load_json(STATE, {}).get("read", []),
             "selected": 0, "offset": 0, "mode": "list", "errors": [],
             "query": "", "prompt": None, "starred": load_json(STARRED, []),
             "source_selected": 0, "source_offset": 0, "source_url": "",
             "source_message": "", "confirm": None}
    try:
        curses.wrapper(run, state)
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
