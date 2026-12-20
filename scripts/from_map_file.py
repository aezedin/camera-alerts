"""Works out exact camera corners and road rules from a downloaded London map file,
so nothing depends on busy public map servers."""
import json, math, re, sys
import osmium

BBOX = (51.40, -0.52, 51.70, 0.00)   # west, north-west and central London, with room to spare
SKIP = {"footway", "cycleway", "path", "steps", "bridleway", "track"}


def norm(s):
    s = s.lower().replace("’", "").replace("'", "").replace(".", "")
    s = re.sub(r"^saint ", "st ", s)
    s = re.sub(r"\bsaint\b", "st", s)
    return re.sub(r"\s+", " ", s).strip()


def dist(a, b):
    la = math.radians((a[0] + b[0]) / 2)
    return math.hypot((a[0] - b[0]) * 111320, (a[1] - b[1]) * 111320 * math.cos(la))


def loading_of(t):
    """Times when deliveries/loading are allowed, from tags like motor_vehicle:conditional=delivery @ (...)."""
    for k in ("motor_vehicle:conditional", "vehicle:conditional", "motorcar:conditional", "goods:conditional"):
        mm = re.search(r"(delivery|destination|yes)\s*@\s*\(([^)]*)\)", t.get(k, ""))
        if mm:
            return mm.group(2)
    return None


def rule_of(t):
    hw = t.get("highway")
    if not hw or hw in SKIP:
        return None
    if hw == "pedestrian":
        # Only pedestrian streets that vehicles can sometimes drive into (loading etc.)
        vt = [t.get(k) for k in ("motor_vehicle", "vehicle", "motorcar", "access")]
        if not any(t.get(k) for k in t if "conditional" in k) and not any(v in ("delivery", "destination", "permissive", "yes") for v in vt):
            return None
        return "Pedestrian zone", None
    mv, mc = t.get("motor_vehicle"), t.get("motorcar")
    cond = t.get("motor_vehicle:conditional") or t.get("motorcar:conditional") or t.get("vehicle:conditional")
    bus = t.get("bus") in ("yes", "designated") or t.get("psv") in ("yes", "designated")
    hours = None
    if cond:
        m = re.match(r"\s*no\s*@\s*\((.*)\)\s*$", cond)
        if m:
            hours = m.group(1)
    if hw == "busway" or (t.get("access") == "no" and bus) or (mv == "no" and bus):
        return "Bus gate, buses only", hours
    if hours:
        return "School street or timed closure", hours
    if mv == "no" or mc == "no":
        return "No motor vehicles", None
    if mv == "destination":
        return "Access only road", None
    return None


class Handler(osmium.SimpleHandler):
    def __init__(self, wanted):
        super().__init__()
        self.wanted = wanted
        self.nodes = {}      # street name -> {node id: (lat, lon)}
        self.rules = []

    def way(self, w):
        t = {k: v for k, v in w.tags}
        if "highway" not in t:
            return
        pts = []
        refs = []
        for n in w.nodes:
            if n.location.valid():
                pts.append((round(n.location.lat, 5), round(n.location.lon, 5)))
                refs.append(n.ref)
        if not pts:
            return
        name = t.get("name")
        if name:
            k = norm(name)
            if k in self.wanted:
                d = self.nodes.setdefault(k, {})
                for r, p in zip(refs, pts):
                    d[r] = p
        r = rule_of(t)
        if r:
            s, w_, n_, e = BBOX
            if any(s < p[0] < n_ and w_ < p[1] < e for p in pts):
                self.rules.append(dict(id=w.id, name=name or "Unnamed road", what=r[0], hours=r[1],
                                       loading=loading_of(t), pts=[list(p) for p in pts]))


def main(pbf):
    cams = json.load(open("data/cameras.json"))
    wanted = set()
    for c in cams:
        if c.get("b"):
            wanted.add(norm(c["a"])); wanted.add(norm(c["b"]))
    h = Handler(wanted)
    h.apply_file(pbf, locations=True, idx="flex_mem")
    print("road rules:", len(h.rules), flush=True)
    json.dump(h.rules, open("data/rules.json", "w"), separators=(",", ":"))

    fixed = 0
    for c in cams:
        if not c.get("b"):
            continue
        A, B = h.nodes.get(norm(c["a"]), {}), h.nodes.get(norm(c["b"]), {})
        shared = [A[k] for k in set(A) & set(B)]
        if not shared:
            continue
        if c.get("lat") is not None:
            approx = (c["lat"], c["lon"])
            best = min(shared, key=lambda p: dist(p, approx))
            if dist(best, approx) > 3000:      # same names elsewhere in London: not this one
                continue
        elif len(shared) == 1 or max(dist(shared[0], p) for p in shared) < 300:
            best = shared[0]
        else:
            continue
        c["lat"], c["lon"], c["exact"] = best[0], best[1], True
        fixed += 1
    json.dump(cams, open("data/cameras.json", "w"), indent=0)
    print("exact corners:", fixed, "of", sum(1 for c in cams if c.get("b")), "junction cameras", flush=True)


if __name__ == "__main__":
    main(sys.argv[1])
