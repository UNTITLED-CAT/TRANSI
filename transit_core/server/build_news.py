#!/usr/bin/env python3
"""Picks the works and closures out of the messages that come with the delays of the whole country.

Usage: build_news.py OUT_JSON_GZ [FEED]

OUT_JSON_GZ may hold the file of the hour before. The feed knows only trips that are still to come, and at
night nearly none, so what was there stays for a day.

The feed has some megabytes and most of its messages say "WLAN verfügbar", so the phone gets this
small file instead. A message names the trips of today that it is about; the app knows their lines.
When it holds stands only in its words, so the dates are looked for there.
Data: DELFI e.V. through gtfs.de, CC BY 4.0.
"""
import datetime, gzip, html, json, os, re, sys, time, urllib.request

from google.transit import gtfs_realtime_pb2

FEED = "https://realtime.gtfs.de/realtime-free.pb"
WORKS = re.compile(
    r"bauarbeit|baustelle|baumaßnahme|\bbau\b|instandhaltung|sperr|umleit|umgeleitet|verleg|ersatz(bus|verkehr|halt)|"
    r"(halt|haltestelle|fahrt|zug|zugaus|haltaus)\w*\b.{0,60}\b(entf[aä]ll|ausf[aä]ll)|entf[aä]llt|entfallen|ausfälle|"
    r"nicht (bedient|angefahren)|(hält|halten)\b.{0,40}\bnicht|fahrplanänderung|streik|unwetter|sturm|hochwasser", re.I | re.S)
# What is no news on the way: the yearly timetable, lifts, equipment, tests.
NOISE = re.compile(r"fahrplanwechsel|rolltreppe|aufz(ug|üge)|wlan|klimaanlage|niederflur|sperrgepäck|fahrradmitnahme|"
                   r"\btest\b|wieder über den regulären|bereits behoben", re.I)
MOST = 1500  # trips of one message
STAYS = 26 * 3600
MONTHS = "januar februar märz april mai juni juli august september oktober november dezember".split()
MONTH = "(" + "|".join(rf"{m[:3]}(?:{m[3:]}|[a-zä]{{0,2}}\.)" if len(m) > 3 else m for m in MONTHS) + ")"
DAY = re.compile(rf"\b(\d{{1,2}})\.(?:\s?[/-]\s?(\d{{1,2}})\.)?\s*(?:{MONTH}|(\d{{1,2}})\.)\s*(\d{{4}}|\d{{2}}(?!\d|:|\s?Uhr))?", re.I)
# An end without a day, as "bis Mitte 2028" or "bis auf Weiteres".
OPEN = re.compile(rf"\bbis\s+(?:\w+\.?\s+){{0,2}}?(?:auf weiteres|anfang|mitte|ende|frühjahr|sommer|herbst|winter|{MONTH}\s+\d{{4}})", re.I)


def text(t):
    all_ = {v.language.lower()[:2]: v.text for v in t.translation}
    s = all_.get("de") or next(iter(all_.values()), "")
    s = re.sub(r"<(br|/p|/li|/div)[^>]*>", "\n", s, flags=re.I)
    s = html.unescape(re.sub(r"<[^>]+>", "", s))
    s = re.sub(r"^\s*(\[DE\]|\((sie|du)\))\s*", "", s.replace("\r", ""), flags=re.I)
    return re.sub(r"\n{3,}", "\n\n", re.sub(r"[ \t\xa0]+", " ", re.sub(r" *\n *", "\n", s))).strip()


def when(words, today):
    """The first and the last day that a text speaks of, each None where it leaves that open."""
    found, year = [], None
    for m in DAY.finditer(words):
        day, night, name, number, y = m.groups()
        month = int(number) if number else next(i for i, n in enumerate(MONTHS, 1) if name.lower()[:3] == n[:3])
        if y:
            year = int(y) + (2000 if len(y) == 2 else 0)
        for d in filter(None, (day, night)):
            found.append((int(d), month, year if y else None, words[max(0, m.start() - 45):m.start()].lower()))
    days = []
    for d, month, y, before in found:
        try:
            options = [datetime.date(k, month, d) for k in ([y] if y else (today.year - 1, today.year, today.year + 1))]
        except ValueError:
            continue
        lead = re.findall(r"\b(ab|seit|vom|von|bis|zum|am|nacht)\b", before)
        days.append((min(options, key=lambda o: abs((o - today).days)), lead[-1] if lead else ""))
    if not days:
        return None, None
    first, last = min(days), max(days)
    begin = None if len(days) == 1 and first[1] in ("bis", "zum") else first[0]
    open_ = OPEN.search(words) or all(lead in ("ab", "seit") for _, lead in days)
    return begin, None if open_ else last[0]


def main():
    feed = gtfs_realtime_pb2.FeedMessage()
    if len(sys.argv) > 2:
        with open(sys.argv[2], "rb") as f:
            feed.ParseFromString(f.read())
    else:
        request = urllib.request.Request(FEED, headers={"User-Agent": "transit-core-app/0.1"})
        with urllib.request.urlopen(request, timeout=120) as r:
            feed.ParseFromString(r.read())
    now, found = int(time.time()), {}
    for e in feed.entity:
        if not e.HasField("alert"):
            continue
        title, body = text(e.alert.header_text), text(e.alert.description_text)
        if not title:
            title, _, body = body.partition("\n")
        if title == body:
            body = ""
        # A single word tells why a train is late, not what to expect.
        if len(title) + len(body) < 30 or NOISE.search(title) or not WORKS.search(title + "\n" + body[:300]):
            continue
        about = e.alert.informed_entity
        n = found.setdefault((title, body), {"title": title, "text": body, "seen": now, "trips": set(), "stops": set()})
        n["trips"].update(i.trip.trip_id for i in about if i.trip.trip_id)
        n["stops"].update(i.stop_id for i in about if i.stop_id)
    old = []
    if os.path.exists(sys.argv[1]):
        with gzip.open(sys.argv[1]) as f:
            old = json.load(f)["news"]
    for n in old:
        if now - n["seen"] < STAYS:
            same = found.setdefault((n["title"], n["text"]), {**n, "trips": set(), "stops": set()})
            same["stops"].update(n["stops"])
            same["trips"].update(n["trips"][:MOST - len(same["trips"])])
    today = datetime.date.today()
    for n in found.values():
        begin, end = when(n["title"] + "\n" + n["text"], today)
        n.update({k: v.isoformat() for k, v in (("from", begin), ("to", end)) if v})
    found = {k: n for k, n in found.items() if n.get("to", "9") >= today.isoformat()}
    news = [{**n, "trips": sorted(n["trips"])[:MOST], "stops": sorted(n["stops"])} for n in found.values()]
    news = sorted((n for n in news if n["trips"] or n["stops"]), key=lambda n: n["title"])
    body = json.dumps({"format": 1, "made": now, "news": news}, ensure_ascii=False, separators=(",", ":"))
    with open(sys.argv[1], "wb") as f:
        f.write(gzip.compress(body.encode(), 9, mtime=0))
    print(len(news), "messages of", sum(e.HasField("alert") for e in feed.entity), datetime.datetime.now().isoformat(" ", "minutes"))


if __name__ == "__main__":
    main()
