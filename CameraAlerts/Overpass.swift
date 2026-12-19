import Foundation

enum Overpass {
    static let servers = ["https://overpass-api.de/api/interpreter",
                          "https://overpass.private.coffee/api/interpreter",
                          "https://maps.mail.ru/osm/tools/overpass/api/interpreter"]
    @MainActor static var lastError = ""
    // After every server fails, stop trying for 10 minutes so the app doesn't sit waiting
    @MainActor static var downUntil = Date.distantPast

    static func query(_ q: String, wait: Double = 10) async -> [[String: Any]]? {
        if await MainActor.run(body: { Date() < downUntil }) { return nil }
        let enc = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        for s in servers {
            guard let url = URL(string: "\(s)?data=\(enc)") else { continue }
            var r = URLRequest(url: url)
            r.setValue("CameraAlerts/1.0 (personal use; github.com/aezedin/camera-alerts)", forHTTPHeaderField: "User-Agent")
            r.timeoutInterval = wait
            do {
                let (d, resp) = try await URLSession.shared.data(for: r)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let els = j["elements"] as? [[String: Any]] {
                    await MainActor.run { lastError = "" }
                    return els
                }
                await MainActor.run { lastError = "Map server \(URL(string: s)?.host ?? s) replied \(code)" }
            } catch {
                await MainActor.run { lastError = "Map server \(URL(string: s)?.host ?? s): \(error.localizedDescription)" }
            }
        }
        await MainActor.run { downUntil = Date().addingTimeInterval(600) }
        return nil
    }
}
