import Foundation
import CoreLocation

// Live road rules from OpenStreetMap: school streets, low-traffic filters, "no motor vehicles",
// bus gates. Works in any borough, even where the council publishes no camera list.
struct RoadRule: Identifiable {
    let id: Int
    let name: String
    let what: String          // e.g. "School street"
    let hours: String?        // e.g. "Mo-Fr 08:15-09:15,14:45-15:45"
    let points: [CLLocation]
    var loading: String? = nil   // times when loading/deliveries are allowed

    func distance(from l: CLLocation) -> Double { points.map { $0.distance(from: l) }.min() ?? .infinity }

    // true = rule is on now, false = off now, nil = couldn't read the hours (treat as on)
    func activeNow(_ date: Date = Date()) -> Bool? {
        guard let h = hours else { return true }
        return RoadRule.isActive(h, date)
    }

    // Reads simple opening-hours text like "Mo-Fr 08:15-09:15,14:45-15:45"
    static func isActive(_ text: String, _ date: Date) -> Bool? {
        let days = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
        let cal = Calendar(identifier: .gregorian)
        let today = cal.component(.weekday, from: date) - 1
        let mins = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        var anyRead = false
        for part in text.split(separator: ";") {
            let p = part.trimmingCharacters(in: .whitespaces)
            var dayOK = true
            var times = p
            // A day or day range on its own ("Su", "Sa-Su") means all day
            if p.range(of: #"^[A-Z][a-z](-[A-Z][a-z])?$"#, options: .regularExpression) != nil {
                let d = p.split(separator: "-").map(String.init)
                if let a = days.firstIndex(of: d[0]) {
                    let b = d.count > 1 ? (days.firstIndex(of: d[1]) ?? a) : a
                    anyRead = true
                    if a <= b ? (a...b).contains(today) : (today >= a || today <= b) { return true }
                }
                continue
            }
            if let r = p.range(of: #"^([A-Z][a-z])(-([A-Z][a-z]))?\s+"#, options: .regularExpression) {
                let d = String(p[r]).trimmingCharacters(in: .whitespaces).split(separator: "-").map(String.init)
                guard let a = days.firstIndex(of: d[0]) else { continue }
                let b = d.count > 1 ? (days.firstIndex(of: d[1]) ?? a) : a
                dayOK = a <= b ? (a...b).contains(today) : (today >= a || today <= b)
                times = String(p[r.upperBound...])
            }
            for span in times.split(separator: ",") {
                let t = span.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
                guard t.count == 2, let s = hm(t[0]), let e = hm(t[1]) else { continue }
                anyRead = true
                // Times that run past midnight, like "16:00-10:00"
                let inside = e > s ? (mins >= s && mins < e) : (mins >= s || mins < e)
                if dayOK && inside { return true }
            }
        }
        return anyRead ? false : nil
    }

    static func hm(_ s: String) -> Int? {
        let x = s.split(separator: ":"); guard x.count == 2, let h = Int(x[0]), let m = Int(x[1]) else { return nil }
        return h * 60 + m
    }
}

@MainActor
final class RulesFinder {
    private(set) var rules: [RoadRule] = []
    private var loadedAround: CLLocation?
    private var busy = false

    private var offline: [RoadRule] = []
    private var offlineTried = false

    struct Stored: Codable { let id: Int; let name: String; let what: String; let hours: String?; let pts: [[Double]]; let loading: String? }

    // West London road rules worked out weekly on GitHub; saved on the phone so they work without signal
    private func loadOffline() async {
        offlineTried = true
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("rules.json")
        if let url = URL(string: Engine.dataURL + "rules.json"),
           let (d, resp) = try? await URLSession.shared.data(from: url), (resp as? HTTPURLResponse)?.statusCode == 200,
           (try? JSONDecoder().decode([Stored].self, from: d)) != nil {
            try? d.write(to: file)
        }
        guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode([Stored].self, from: d) else { return }
        offline = s.map { RoadRule(id: $0.id, name: $0.name, what: $0.what, hours: $0.hours,
                                   points: $0.pts.compactMap { $0.count == 2 ? CLLocation(latitude: $0[0], longitude: $0[1]) : nil },
                                   loading: $0.loading) }
        if rules.isEmpty { rules = offline }
    }

    var offlineCount: Int { offline.count }

    // Reload when we've moved from the last place we looked
    func refreshIfNeeded(_ here: CLLocation) async {
        if busy { return }
        if !offlineTried { busy = true; await loadOffline(); busy = false }
        // The weekly data covers west London; only ask the map server live outside it
        let inArea = here.coordinate.latitude > 51.44 && here.coordinate.latitude < 51.64
                  && here.coordinate.longitude > -0.46 && here.coordinate.longitude < -0.08
        if inArea && !offline.isEmpty { rules = offline; return }
        if let c = loadedAround, c.distance(from: here) < 800 { return }
        busy = true; defer { busy = false }
        if let r = await fetch(around: here) { rules = r; loadedAround = here }
    }

    private func fetch(around l: CLLocation) async -> [RoadRule]? {
        let la = l.coordinate.latitude, lo = l.coordinate.longitude
        let q = """
        [out:json][timeout:25];
        (
          way(around:1500,\(la),\(lo))["highway"]["motor_vehicle"~"^(no|destination)$"];
          way(around:1500,\(la),\(lo))["highway"]["motorcar"="no"];
          way(around:1500,\(la),\(lo))["highway"]["motor_vehicle:conditional"];
          way(around:1500,\(la),\(lo))["highway"]["motorcar:conditional"];
          way(around:1500,\(la),\(lo))["highway"]["vehicle:conditional"];
          way(around:1500,\(la),\(lo))["highway"="busway"];
          way(around:1500,\(la),\(lo))["highway"]["access"="no"]["bus"~"^(yes|designated)$"];
          way(around:1500,\(la),\(lo))["highway"]["access"="no"]["psv"~"^(yes|designated)$"];
        );
        out tags geom;
        """
        guard let els = await Overpass.query(q, wait: 30) else { return nil }
        return els.compactMap { e in
            guard let id = e["id"] as? Int, let tags = e["tags"] as? [String: String],
                  let geom = e["geometry"] as? [[String: Double]] else { return nil }
            // Skip footpaths and cycle paths: cars never drive those anyway
            if ["footway", "cycleway", "path", "pedestrian", "steps", "bridleway"].contains(tags["highway"] ?? "") { return nil }
            let cond = tags["motor_vehicle:conditional"] ?? tags["motorcar:conditional"] ?? tags["vehicle:conditional"]
            var hours: String? = nil
            if let c = cond, c.hasPrefix("no"), let open = c.firstIndex(of: "("), let close = c.lastIndex(of: ")") {
                hours = String(c[c.index(after: open)..<close])
            } else if cond != nil, tags["motor_vehicle"] != "no", tags["motorcar"] != "no" {
                return nil   // a conditional that allows, not forbids
            }
            let what: String
            if tags["highway"] == "busway" || tags["bus"] != nil || tags["psv"] != nil { what = "Bus gate, buses only" }
            else if hours != nil { what = "School street or timed closure" }
            else if tags["motor_vehicle"] == "destination" { what = "Access only road" }
            else { what = "No motor vehicles" }
            let pts = geom.compactMap { g in g["lat"].flatMap { la in g["lon"].map { CLLocation(latitude: la, longitude: $0) } } }
            return RoadRule(id: id, name: tags["name"] ?? "Unnamed road", what: what, hours: hours, points: pts)
        }
    }
}
