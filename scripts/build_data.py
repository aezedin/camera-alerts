"""Runs weekly on GitHub: works out exact camera positions and west London road rules,
so the phone app can download ready-made data instead of asking map servers itself."""
import csv, io, json, re, sys, time, urllib.parse, urllib.request

UA = {"User-Agent": "CameraAlerts/1.0 (personal use; github.com/aezedin/camera-alerts)"}
OVERPASS = ["https://overpass-api.de/api/interpreter", "https://overpass.private.coffee/api/interpreter"]
BARNET_CSV = "https://open.barnet.gov.uk/download/2g112/wwt/MTC%20locations%20for%20website%20v12.06.csv"
# West and north-west London, with room around the edges
BBOX = (51.44, -0.46, 51.64, -0.08)


def get(url, data=None, timeout=120):
    req = urllib.request.Request(url, data=data, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def overpass(q, timeout=90, tries=2):
    for s in OVERPASS:
        for attempt in range(tries):
            try:
                body = urllib.parse.urlencode({"data": q}).encode()
                return json.loads(get(s, body, timeout))["elements"]
            except Exception as e:
                print("overpass", s, "attempt", attempt, e, file=sys.stderr)
                time.sleep(10 * (attempt + 1))
    return None


def nominatim(q):
    url = "https://nominatim.openstreetmap.org/search?" + urllib.parse.urlencode(
        {"format": "json", "limit": 1, "countrycodes": "gb", "q": q})
    try:
        r = json.loads(get(url, timeout=30))
        time.sleep(1.1)
        return (float(r[0]["lat"]), float(r[0]["lon"])) if r else None
    except Exception as e:
        print("nominatim", q, e, file=sys.stderr)
        time.sleep(2)
        return None


def name_re(s):
    s = re.escape(s.replace('"', ""))
    return s.replace("'", "['’]?").replace("\\'", "['’]?")


def junction(a, b, near):
    """Exact corner: search only around a known nearby point, which is quick."""
    la, lo = near
    q = f'[out:json][timeout:25];way(around:900,{la},{lo})["name"~"^{name_re(a)}$",i]->.w1;' \
        f'way(around:900,{la},{lo})["name"~"^{name_re(b)}$",i]->.w2;node(w.w1)(w.w2);out 1;'
    els = overpass(q, timeout=35, tries=1)
    time.sleep(1)
    if els:
        return els[0]["lat"], els[0]["lon"]
    return None


def borough(c):
    a = c.get("area") or c["council"]
    return re.sub(r"^(London Borough of|Royal Borough of|City of)\s+", "", a).replace("&", "and")


def barnet_rows():
    text = get(BARNET_CSV).decode("utf-8", "replace")
    out, seen = [], set()
    for row in list(csv.reader(io.StringIO(text)))[1:]:
        if len(row) < 6 or not row[1].strip():
            continue
        c = re.sub(r"\s*\([^)]*\)", "", row[1])
        c = re.sub(r"(?i)\b(junction with|j/w|jw|jct with|o/s|outside)\b", ",", c)
        c = re.sub(r"(?i)\b[AB]\d{1,4}\b", "", c)
        c = re.sub(r"(?i)\s+[NWSE]{1,2}\d{1,2}[A-Z]?\b", "", c)
        parts = [p.strip().title() for p in re.split(r"[,/]", c) if p.strip()]
        if not parts:
            continue
        a, b = parts[0], (parts[1] if len(parts) > 1 else "")
        key = (a, b)
        if key in seen:
            continue
        seen.add(key)
        out.append(dict(council="Barnet", a=a, b=b, type=f"{row[3].strip()}, {row[5].strip()}",
                        area="London Borough of Barnet", place=b or None))
    return out


def cameras(deadline):
    base = json.load(open("CameraAlerts/cameras.json"))
    try:
        base += barnet_rows()
    except Exception as e:
        print("barnet", e, file=sys.stderr)
    # Pick up where the last run stopped: keep everything already worked out
    try:
        old = {(x["council"], x["a"], x.get("b", "")): x for x in json.load(open("data/cameras.json"))}
        for c in base:
            o = old.get((c["council"], c["a"], c.get("b", "")))
            if o and o.get("lat") is not None and c.get("lat") is None:
                c["lat"], c["lon"], c["exact"] = o["lat"], o["lon"], o.get("exact", False)
                c["tried"] = o.get("tried", False)
    except Exception:
        pass
    for n, c in enumerate(base, 1):
        if time.time() > deadline:
            print("time's up, saving progress", flush=True)
            break
        # Done already: has a position, and either exact or the corner search was already tried
        if c.get("lat") is not None and (c.get("exact") or not c.get("b") or c.get("tried")):
            continue
        if c.get("lat") is None:
            place = "" if c["council"] == "Barnet" else (c.get("place") or "")
            p = nominatim(", ".join(x for x in [c["a"], place, borough(c), "London"] if x))
            if p:
                c["lat"], c["lon"], c["exact"] = p[0], p[1], False
        p = (c["lat"], c["lon"]) if c.get("lat") is not None else None
        if c.get("b") and p and not c.get("exact"):
                c["tried"] = True
                hit = junction(c["a"], c["b"], p)
                if hit:
                    c["lat"], c["lon"], c["exact"] = hit[0], hit[1], True
        print(n, c["a"], c.get("b"), c.get("lat"), c.get("exact"), flush=True)
        if n % 10 == 0:   # save as we go, so a cut-off run still keeps its work
            json.dump(base, open("data/cameras.json", "w"), indent=0)
    json.dump(base, open("data/cameras.json", "w"), indent=0)
    return base


def rules():
    S, W, N, E = BBOX
    out, seen = [], set()
    steps = 4
    for i in range(steps):
        for j in range(steps):
            s = S + (N - S) * i / steps; n = S + (N - S) * (i + 1) / steps
            w = W + (E - W) * j / steps; e = W + (E - W) * (j + 1) / steps
            for r in rules_tile(f"({s:.4f},{w:.4f},{n:.4f},{e:.4f})"):
                if r["id"] not in seen:
                    seen.add(r["id"]); out.append(r)
            print("rules tile", i, j, "total", len(out), flush=True)
            time.sleep(3)
    return out


def rules_tile(bb):
    q = f"""[out:json][timeout:80];
(
  way{bb}["highway"]["motor_vehicle"~"^(no|destination)$"];
  way{bb}["highway"]["motorcar"="no"];
  way{bb}["highway"]["motor_vehicle:conditional"];
  way{bb}["highway"]["motorcar:conditional"];
  way{bb}["highway"]["vehicle:conditional"];
  way{bb}["highway"="busway"];
  way{bb}["highway"]["access"="no"]["bus"~"^(yes|designated)$"];
  way{bb}["highway"]["access"="no"]["psv"~"^(yes|designated)$"];
);
out tags geom;"""
    els = overpass(q, timeout=60, tries=1) or []
    out = []
    skip = {"footway", "cycleway", "path", "pedestrian", "steps", "bridleway", "service", "track"}
    for el in els:
        t = el.get("tags", {})
        if t.get("highway") in skip or "geometry" not in el:
            continue
        cond = t.get("motor_vehicle:conditional") or t.get("motorcar:conditional") or t.get("vehicle:conditional")
        hours = None
        if cond:
            m = re.match(r"\s*no\s*@\s*\((.*)\)\s*$", cond)
            if m:
                hours = m.group(1)
            elif t.get("motor_vehicle") != "no" and t.get("motorcar") != "no":
                continue
        if t.get("highway") == "busway" or "bus" in t or "psv" in t:
            what = "Bus gate, buses only"
        elif hours:
            what = "School street or timed closure"
        elif t.get("motor_vehicle") == "destination":
            what = "Access only road"
        else:
            what = "No motor vehicles"
        pts = [[round(g["lat"], 5), round(g["lon"], 5)] for g in el["geometry"]]
        out.append(dict(id=el["id"], name=t.get("name", "Unnamed road"), what=what, hours=hours, pts=pts))
    return out


if __name__ == "__main__":
    import os
    start = time.time()
    # Road rules first if there are none yet or they're a week old (they matter most for school streets)
    try:
        fresh = time.time() - float(open("data/rules_updated.txt").read().strip()) < 6 * 86400
    except Exception:
        fresh = False
    if not fresh:
        r = rules()
        print("rules:", len(r), flush=True)
        if r:
            json.dump(r, open("data/rules.json", "w"), separators=(",", ":"))
            open("data/rules_updated.txt", "w").write(str(time.time()))
    c = cameras(deadline=start + 38 * 60)
    print("cameras:", len(c), "placed:", sum(1 for x in c if x.get("lat") is not None),
          "exact:", sum(1 for x in c if x.get("exact")), flush=True)
