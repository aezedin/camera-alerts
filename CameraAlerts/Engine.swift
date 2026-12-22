import Foundation
import CoreLocation
import AVFoundation
import UserNotifications
import MapKit

struct Camera: Codable, Identifiable, Hashable {
    var council: String
    var a: String
    var b: String
    var type: String
    var area: String?
    var place: String?
    var lat: Double?
    var lon: Double?
    var exact: Bool?
    var pinned: Bool?
    var handFixed: Bool?
    var banned: String?    // times when no vehicles at all, not even loading
    var loading: String?   // times when only loading is allowed
    var uid: String?       // stable id for your own pins
    var addedAt: Double?   // when you pinned it
    var nowNote: String {
        if let b = banned, RoadRule.isActive(b, Date()) == true { return "No vehicles now, even loading." }
        if let l = loading, RoadRule.isActive(l, Date()) == true { return "Loading only now." }
        return ""
    }
    var id: String { uid ?? "\(council)|\(a)|\(b)|\(lat ?? 0)" }
    var name: String { b.isEmpty ? a : "\(a) / \(b)" }
    var spokenType: String { type.replacingOccurrences(of: #"^[\d /]+"#, with: "", options: .regularExpression) }
    var location: CLLocation? { lat.flatMap { la in lon.map { CLLocation(latitude: la, longitude: $0) } } }
}

@MainActor
final class Engine: NSObject, ObservableObject, CLLocationManagerDelegate, UNUserNotificationCenterDelegate {
    @Published var cameras: [Camera] = []
    @Published var pins: [Camera] = []
    @Published var running = false
    @Published var nearest: [(Camera, Double)] = []
    @Published var progress = ""
    @Published var alertText = ""
    @Published var alertMetres: Double? = nil
    @Published var offCouncils: Set<String> = []
    @Published var warnDistance: Double = 250

    private let lm = CLLocationManager()
    private let voice = AVSpeechSynthesizer()
    private var lastSaid: [String: Date] = [:]
    private var here: CLLocation?

    private var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static let shared = Engine()
    @Published var pendingPin: Camera? = nil   // shows the sign picker
    private var lastPinAt = Date.distantPast

    override init() {
        super.init()
        lm.delegate = self
        lm.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        lm.activityType = .automotiveNavigation
        lm.distanceFilter = 5
        lm.pausesLocationUpdatesAutomatically = false
        cameras = load("cameras-placed.json") ?? Bundle.main.url(forResource: "cameras", withExtension: "json").flatMap { try? JSONDecoder().decode([Camera].self, from: Data(contentsOf: $0)) } ?? []
        pins = load("pins.json") ?? []
        for i in pins.indices where pins[i].uid == nil { pins[i].uid = UUID().uuidString }
        Task { await nameOldPins() }
        Task {
            await restorePins()
            if UserDefaults.standard.bool(forKey: "backupPending") { await backupNow() }
        }
        // Version 2 reads Barnet's list better: drop the old Barnet rows so they're downloaded again
        if (load("dataver.json") as Int?) ?? 1 < 2 {
            cameras.removeAll { $0.council == "Barnet" }
            save(cameras, "cameras-placed.json"); save(2, "dataver.json")
        }
        if let off: [String] = load("off.json") { offCouncils = Set(off) }
        if let d: Double = load("dist.json") { warnDistance = d }
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        Task { await placeCameras() }
    }

    func load<T: Decodable>(_ f: String) -> T? { try? JSONDecoder().decode(T.self, from: Data(contentsOf: docs.appendingPathComponent(f))) }
    func save<T: Encodable>(_ v: T, _ f: String) { try? JSONEncoder().encode(v).write(to: docs.appendingPathComponent(f)) }
    func saveSettings() { save(Array(offCouncils), "off.json"); save(warnDistance, "dist.json") }

    // Barnet publishes its camera list as a spreadsheet; download it and add any new rows
    func loadBarnet() async {
        guard let url = URL(string: "https://open.barnet.gov.uk/download/2g112/wwt/MTC%20locations%20for%20website%20v12.06.csv"),
              let (d, _) = try? await URLSession.shared.data(from: url),
              let text = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) else { return }
        var known = Set(cameras.map(\.id))
        for row in Engine.csvRows(text).dropFirst() where row.count >= 6 {
            let desc = row[1].trimmingCharacters(in: .whitespaces)
            if desc.isEmpty { continue }
            // "A5 WEST HENDON BROADWAY, JUNCTION WITH STATION ROAD" -> "West Hendon Broadway" + "Station Road"
            var clean = desc.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
            clean = clean.replacingOccurrences(of: #"(?i)\b(junction with|j/w|jw|jct with|o/s|outside)\b"#, with: ",", options: .regularExpression)
            clean = clean.replacingOccurrences(of: #"(?i)\b[AB]\d{1,4}\b"#, with: "", options: .regularExpression)
            clean = clean.replacingOccurrences(of: #"(?i)\s+[NWSE]{1,2}\d{1,2}[A-Z]?\b"#, with: "", options: .regularExpression)
            let parts = clean.split(whereSeparator: { $0 == "," || $0 == "/" })
                .map { $0.trimmingCharacters(in: .whitespaces).capitalized }.filter { !$0.isEmpty }
            let cam = Camera(council: "Barnet", a: parts.first ?? clean, b: parts.count > 1 ? parts[1] : "",
                             type: "\(row[3].trimmingCharacters(in: .whitespaces)), \(row[5].trimmingCharacters(in: .whitespaces))",
                             area: "London Borough of Barnet", place: parts.count > 1 ? parts[1] : nil)
            if known.insert(cam.id).inserted { cameras.append(cam) }
        }
        save(cameras, "cameras-placed.json")
    }

    static func csvRows(_ s: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        var it = Array(s.replacingOccurrences(of: "\r\n", with: "\n")).makeIterator()
        var pending: Character? = nil
        while let ch = pending ?? it.next() {
            pending = nil
            if quoted {
                if ch == "\"" { if let n = it.next() { if n == "\"" { field.append("\"") } else { quoted = false; pending = n } } else { quoted = false } }
                else { field.append(ch) }
            } else if ch == "\"" { quoted = true }
            else if ch == "," { row.append(field); field = "" }
            else if ch == "\n" { row.append(field); rows.append(row); row = []; field = "" }
            else { field.append(ch) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    static let dataURL = "https://raw.githubusercontent.com/aezedin/camera-alerts/main/data/"
    static func key(_ c: Camera) -> String { "\(c.council)|\(c.a)|\(c.b)".lowercased() }

    // Exact positions worked out each week on GitHub: download and merge, keeping hand-fixed spots
    func syncFromGitHub() async {
        guard let url = URL(string: Engine.dataURL + "cameras.json"),
              let (d, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let remote = try? JSONDecoder().decode([Camera].self, from: d), !remote.isEmpty else { return }
        var byKey = Dictionary(cameras.map { (Engine.key($0), $0) }, uniquingKeysWith: { a, _ in a })
        for r in remote {
            let k = Engine.key(r)
            if var local = byKey[k] {
                local.type = r.type; local.banned = r.banned; local.loading = r.loading
                if local.handFixed != true, r.lat != nil, (r.exact == true || local.lat == nil) {
                    local.lat = r.lat; local.lon = r.lon; local.exact = r.exact
                }
                byKey[k] = local
            } else { byKey[k] = r }
        }
        // Your-ticket spots renamed or removed on GitHub: drop the old copy unless you fixed it by hand
        let remoteKeys = Set(remote.map(Engine.key))
        byKey = byKey.filter { k, v in v.council != "Your tickets" || v.handFixed == true || remoteKeys.contains(k) }
        let order = cameras.map(Engine.key)
        cameras = order.compactMap { byKey.removeValue(forKey: $0) } + byKey.values.sorted { $0.council < $1.council }
        save(cameras, "cameras-placed.json")
    }

    // Find each camera's position once, from OpenStreetMap, then keep it on the phone
    @Published var placing = false

    func placeCameras(force: Bool = false) async {
        if placing { return }
        placing = true; defer { placing = false }
        progress = "Downloading exact positions…"
        await syncFromGitHub()
        if !cameras.contains(where: { $0.council == "Barnet" }) { await loadBarnet() }
        if force { for i in cameras.indices where cameras[i].handFixed != true { cameras[i].lat = nil; cameras[i].exact = nil } ; await syncFromGitHub() }
        // Anything not yet placed is tried again each time the app opens
        // Also retry junctions that only have a rough position, to get the exact corner
        let todo = cameras.indices.filter { cameras[$0].lat == nil }
        var n = 0, failed = 0
        for i in todo {
            n += 1
            progress = "Finding camera positions: \(n) of \(todo.count)\(failed > 0 ? " (\(failed) not found yet)" : "")\(Overpass.lastError.isEmpty ? "" : "\n" + Overpass.lastError)"
            let c = cameras[i]
            var hit: (Double, Double, Bool)? = nil
            let near = await appleMaps(c)
            if !c.b.isEmpty, let n = near { hit = await junction(c.a, c.b, aroundLat: n.0, lon: n.1) }
            if hit == nil { hit = near }
            if hit == nil { hit = await road(c) }
            if hit == nil { failed += 1 }
            if let h = hit { cameras[i].lat = h.0; cameras[i].lon = h.1; cameras[i].exact = h.2 } else { cameras[i].exact = false }
            save(cameras, "cameras-placed.json")
            try? await Task.sleep(nanoseconds: 1_100_000_000)
        }
        let placed = cameras.filter { $0.lat != nil }.count
        let exact = cameras.filter { $0.exact == true }.count
        progress = "\(placed) cameras ready (\(exact) exact), plus \(pins.count) of your pins"
    }

    // "London Borough of Hammersmith and Fulham" -> "Hammersmith and Fulham"
    static func boroughName(_ c: Camera) -> String {
        let a = c.area ?? c.council
        return a.replacingOccurrences(of: #"^(London Borough of|Royal Borough of|City of)\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&", with: "and")
    }

    // Backup: Apple Maps search, built into every iPhone
    private func appleMaps(_ c: Camera) async -> (Double, Double, Bool)? {
        let text = c.b.isEmpty ? "\(c.a), \(c.place ?? Engine.boroughName(c)), London"
                               : "\(c.a) and \(c.b), \(Engine.boroughName(c)), London"
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = text
        req.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 51.51, longitude: -0.20), latitudinalMeters: 40000, longitudinalMeters: 40000)
        guard let res = try? await MKLocalSearch(request: req).start(), let item = res.mapItems.first else { return nil }
        let co = item.placemark.coordinate
        // Ignore anything outside Greater London
        guard co.latitude > 51.28, co.latitude < 51.70, co.longitude > -0.52, co.longitude < 0.34 else { return nil }
        return (co.latitude, co.longitude, false)
    }

    // Exact corner: look only within 600 m of where Apple Maps put it, which is quick for the map server
    private func junction(_ a: String, _ b: String, aroundLat la: Double, lon lo: Double) async -> (Double, Double, Bool)? {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\"", with: "") }
        let names = { (s: String) -> String in
            // match "St John's" with either apostrophe style
            esc(s).replacingOccurrences(of: "'", with: "['’]?")
        }
        let q = "[out:json][timeout:10];way(around:600,\(la),\(lo))[\"name\"~\"^\(names(a))$\",i]->.w1;way(around:600,\(la),\(lo))[\"name\"~\"^\(names(b))$\",i]->.w2;node(w.w1)(w.w2);out 1;"
        guard let e = await Overpass.query(q)?.first,
              let x = e["lat"] as? Double, let y = e["lon"] as? Double else { return nil }
        return (x, y, true)
    }

    private func road(_ c: Camera) async -> (Double, Double, Bool)? {
        let borough = Engine.boroughName(c)
        // Barnet's second part is often a junction or area, which confuses the search: use the street only
        let place = c.council == "Barnet" ? "" : (c.place ?? "")
        let q = [c.a, place, borough, "London"].filter { !$0.isEmpty }.joined(separator: ", ")
        var comps = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        comps.queryItems = [.init(name: "format", value: "json"), .init(name: "limit", value: "1"), .init(name: "countrycodes", value: "gb"), .init(name: "q", value: q)]
        var r = URLRequest(url: comps.url!)
        r.setValue("CameraAlerts/1.0 (personal use; github.com/aezedin/camera-alerts)", forHTTPHeaderField: "User-Agent")
        r.timeoutInterval = 8
        guard let (d, _) = try? await URLSession.shared.data(for: r),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]], let f = arr.first,
              let la = Double(f["lat"] as? String ?? ""), let lo = Double(f["lon"] as? String ?? "") else { return nil }
        return (la, lo, false)
    }

    // Driving
    func toggle() {
        if running {
            lm.stopUpdatingLocation(); running = false; alertMetres = nil; alertText = ""
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        lm.requestAlwaysAuthorization()
        lm.allowsBackgroundLocationUpdates = true
        lm.showsBackgroundLocationIndicator = true
        lm.startUpdatingLocation()
        running = true
        speak("Camera alerts on.")
    }

    // A fresh GPS fix, even if "Start driving" isn't on
    func currentLocation() async -> CLLocation? {
        if let h = here, Date().timeIntervalSince(h.timestamp) < 20 { return h }
        if let l = lm.location, Date().timeIntervalSince(l.timestamp) < 20 { return l }
        lm.requestLocation()
        for _ in 0..<16 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let h = here, Date().timeIntervalSince(h.timestamp) < 20 { return h }
        }
        return lm.location
    }

    // "Camera here": save the spot at once, then ask for the sign (or use the one Siri was told)
    func pinHere(kind: SignKind? = nil) async {
        guard let h = await currentLocation() else { speak("No GPS yet. Try again in a moment."); return }
        // Double tap, or a pin you already made here: use that one
        if let p = pins.first(where: { $0.location.map { $0.distance(from: h) < 30 } ?? false }) {
            if let k = kind { setKind(p, k) } else if Date().timeIntervalSince(lastPinAt) > 5 { pendingPin = p }
            return
        }
        // A camera the app already knows about, right here
        if kind == nil, let known = cameras.first(where: { $0.location.map { $0.distance(from: h) < 30 } ?? false }) {
            speak("Already known. \(Kind.of(known).label). \(known.name).")
            return
        }
        lastPinAt = Date()
        var p = Camera(council: "Your pin", a: "Camera", b: "", type: kind?.typeText ?? "Camera",
                       lat: h.coordinate.latitude, lon: h.coordinate.longitude, exact: true, pinned: true)
        p.uid = UUID().uuidString
        p.addedAt = Date().timeIntervalSince1970
        pins.insert(p, at: 0)
        savePins()
        // Live straight away: shows in the nearest list now, and warns on your next pass
        lastSaid[p.id] = Date().addingTimeInterval(-570)
        check(h)
        if let k = kind { speak("Saved. \(k.title) camera.") } else { speak("Pinned. Pick the sign."); pendingPin = p }
        // Street name, for the list and the spoken warning
        let id = p.id
        if let street = try? await CLGeocoder().reverseGeocodeLocation(h).first?.thoroughfare,
           let i = pins.firstIndex(where: { $0.id == id }) {
            pins[i].a = street
            savePins()
        }
    }

    // Save on the phone, then back up to GitHub a few seconds later (several changes go up together)
    @Published var backupStatus = ""
    private var backupTask: Task<Void, Never>?
    func savePins() {
        save(pins, "pins.json")
        backupTask?.cancel()
        backupTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { return }
            await backupNow()
        }
    }
    func backupNow() async {
        guard Backup.token != nil else { return }
        backupStatus = "Backing up…"
        backupStatus = await Backup.upload(pins)
        UserDefaults.standard.set(backupStatus.hasPrefix("Backed up") ? false : true, forKey: "backupPending")
    }
    // New phone or reinstall with no pins: bring them back from GitHub
    func restorePins() async {
        guard pins.isEmpty, let saved = await Backup.download(), !saved.isEmpty else { return }
        pins = saved
        save(pins, "pins.json")
        backupStatus = "Restored \(saved.count) pins from GitHub"
    }

    func setKind(_ p: Camera, _ k: SignKind) {
        guard let i = pins.firstIndex(where: { $0.id == p.id }) else { return }
        pins[i].type = k.typeText
        savePins()
        if let h = here { check(h) }
        speak("Saved. \(k.title) camera.")
    }

    func removePin(_ c: Camera) { pins.removeAll { $0.id == c.id }; savePins() }

    // Put a camera exactly where it really is: from the map, or from where you're standing
    func move(_ c: Camera, lat: Double, lon: Double) {
        if c.pinned == true, let i = pins.firstIndex(where: { $0.id == c.id }) {
            pins[i].lat = lat; pins[i].lon = lon; savePins()
        } else if let i = cameras.firstIndex(where: { $0.id == c.id }) {
            cameras[i].lat = lat; cameras[i].lon = lon; cameras[i].exact = true; cameras[i].handFixed = true
            save(cameras, "cameras-placed.json")
        }
        lastSaid[c.id] = nil
    }

    func moveHere(_ c: Camera) {
        guard let h = here ?? lm.location else { speak("No GPS yet."); return }
        move(c, lat: h.coordinate.latitude, lon: h.coordinate.longitude)
        speak("Camera moved to here.")
    }

    var allCameras: [Camera] { pins + cameras }

    // Show the banner even while this app is on screen
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    // Three alerts 2 seconds apart, so the watch buzzes three times and can't be mistaken for a message
    func buzz(_ n: UNMutableNotificationContent, id: String) {
        let c = UNUserNotificationCenter.current()
        for (i, delay) in [0.0].enumerated() {
            let trigger = delay == 0 ? nil : UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            c.add(UNNotificationRequest(identifier: "\(id)-\(Date().timeIntervalSince1970)-\(i)", content: n, trigger: trigger))
        }
        // Tidy up: leave only one banner on the phone after the buzzing
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            c.getDeliveredNotifications { list in
                let extra = list.filter { $0.request.identifier.hasPrefix(id) && !$0.request.identifier.hasSuffix("-0") }
                c.removeDeliveredNotifications(withIdentifiers: extra.map(\.request.identifier))
            }
        }
    }

    // Pretend warning 6 seconds from now, to check the watch buzzes
    func testAlert() {
        let n = UNMutableNotificationContent()
        n.title = "Test: camera ahead"; n.body = "If you can read this on your watch, warnings will reach it."; n.sound = .default
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.buzz(n, id: "test") }
        speak("Test alert in 6 seconds. Lock your phone now.")
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let l = locs.last, l.horizontalAccuracy < 80 else { return }
        Task { @MainActor in self.check(l) }
    }

    private let finder = RulesFinder()
    @Published var ruleText = ""

    // Warn when you're about to enter a road with a live restriction (100 m)
    private func checkRules(_ l: CLLocation) {
        Task { await finder.refreshIfNeeded(l) }
        let near = finder.rules.map { ($0, $0.distance(from: l)) }.filter { $0.1 < min(100, warnDistance) }.sorted { $0.1 < $1.1 }
        guard let (r, m) = near.first else { ruleText = ""; return }
        let on = r.activeNow()
        if on == false && r.loading == nil { ruleText = "\(r.name): \(r.what), not active now"; return }
        var note = ""
        if let l = r.loading { note = RoadRule.isActive(l, Date()) == true ? " Loading only now." : " No vehicles now, even loading." }
        ruleText = "\(r.name): \(r.what)\(r.hours.map { " (\($0))" } ?? "")\(note)"
        let key = "rule\(r.id)"
        if let t = lastSaid[key], Date().timeIntervalSince(t) < 600 { return }
        lastSaid[key] = Date()
        speak("\(r.what) in \(Engine.yardsSpoken(m)). \(r.name).\(note.isEmpty ? " Don't turn in." : note)")
        let n = UNMutableNotificationContent()
        n.title = "Restricted road ahead"; n.body = "\(r.name), \(Engine.yardsText(m)). \(r.what).\(note)"; n.sound = .default
        buzz(n, id: key)
    }

    private func check(_ l: CLLocation) {
        here = l
        checkRules(l)
        let live = (cameras.filter { $0.lat != nil && !offCouncils.contains($0.council) } + pins)
        let sorted = live.compactMap { c in c.location.map { (c, $0.distance(from: l)) } }.sorted { $0.1 < $1.1 }
        nearest = Array(sorted.prefix(6))
        guard let (c, m) = sorted.first, m < warnDistance else { alertMetres = nil; alertText = ""; return }
        alertMetres = m
        let k = Kind.of(c)
        alertText = "\(k.label)\n\(c.name)\(c.nowNote.isEmpty ? "" : "\n" + c.nowNote)"
        let what = k.label == "Camera, type unknown" ? "Camera" : "\(k.label) camera"
        // Second call when you're right at it: about 10 yards
        if m < 12 {
            let nearKey = c.id + "-near"
            if lastSaid[nearKey].map({ Date().timeIntervalSince($0) < 600 }) != true {
                lastSaid[nearKey] = Date()
                if lastSaid[c.id] == nil { lastSaid[c.id] = Date() }
                speak("\(what), 10 yards.")
            }
            return
        }
        if let t = lastSaid[c.id], Date().timeIntervalSince(t) < 600 { return }
        lastSaid[c.id] = Date()
        speak("\(what) in \(Engine.yardsSpoken(m)). \(c.name). \(c.nowNote)")
        let n = UNMutableNotificationContent()
        n.title = "\(what) ahead"; n.body = "\(c.name), \(Engine.yardsText(m))"; n.sound = .default
        buzz(n, id: c.id)
    }

    // Most natural English voices on this phone, best first (Premium, then Enhanced, then basic)
    var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { a, b in
                if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
                if (a.language == "en-GB") != (b.language == "en-GB") { return a.language == "en-GB" }
                return a.name < b.name
            }
    }
    @Published var voiceID: String = UserDefaults.standard.string(forKey: "voiceID") ?? ""
    var chosenVoice: AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice(identifier: voiceID) ?? voices.first ?? AVSpeechSynthesisVoice(language: "en-GB")
    }
    func setVoice(_ id: String) {
        voiceID = id
        UserDefaults.standard.set(id, forKey: "voiceID")
        speak("Yellow box junction camera in 110 yards. New Broadway.")
    }

    // Distances in yards, like UK road signs; miles once it's half a mile or more
    static func yards(_ m: Double) -> Int { Int((m * 1.0936 / 5).rounded() * 5) }
    static func yardsText(_ m: Double) -> String {
        let y = m * 1.0936
        return y >= 880 ? String(format: "%.1f mi", y / 1760) : "\(yards(m)) yd"
    }
    static func yardsSpoken(_ m: Double) -> String {
        let y = m * 1.0936
        return y >= 880 ? String(format: "%.1f miles", y / 1760) : "\(yards(m)) yards"
    }

    // Old pins named "Pinned camera 1" etc.: look up their street once
    func nameOldPins() async {
        for p in pins where p.a.hasPrefix("Pinned camera") {
            guard let l = p.location,
                  let street = try? await CLGeocoder().reverseGeocodeLocation(l).first?.thoroughfare,
                  let i = pins.firstIndex(where: { $0.id == p.id }) else { continue }
            pins[i].a = street
            savePins()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
    }

    func speak(_ s: String) {
        try? AVAudioSession.sharedInstance().setActive(true)
        let u = AVSpeechUtterance(string: s)
        u.voice = chosenVoice
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        u.prefersAssistiveTechnologySettings = false
        voice.speak(u)
    }
}
