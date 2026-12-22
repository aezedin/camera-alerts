import Foundation
import Security
import SwiftUI

// Your GitHub key, kept in the iPhone's Keychain (encrypted), never in a plain file
enum Keychain {
    static let service = "uk.aezedin.cameraalerts"
    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ key: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let v = value, !v.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(v.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

// Saves your pins to data/pins.json in your camera-alerts repo
enum Backup {
    static let api = URL(string: "https://api.github.com/repos/aezedin/camera-alerts/contents/data/pins.json")!
    static let raw = URL(string: "https://raw.githubusercontent.com/aezedin/camera-alerts/main/data/pins.json")!
    static var token: String? { Keychain.get("github-token") }

    static func request(_ method: String, body: Data? = nil) -> URLRequest? {
        guard let t = token else { return nil }
        var r = URLRequest(url: api)
        r.httpMethod = method
        r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.httpBody = body
        r.timeoutInterval = 20
        return r
    }

    // Returns a short status line for the app
    static func upload(_ pins: [Camera]) async -> String {
        guard let get = request("GET") else { return "Not set up: add your GitHub key" }
        var sha: String? = nil
        if let (d, resp) = try? await URLSession.shared.data(for: get) {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { return "GitHub refused the key (\(code)). Check it in Back up pins." }
            sha = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["sha"] as? String
        }
        guard let data = try? JSONEncoder().encode(pins) else { return "Couldn't prepare the pins" }
        var body: [String: Any] = ["message": "Update pins from phone (\(pins.count))", "content": data.base64EncodedString(), "branch": "main"]
        if let s = sha { body["sha"] = s }
        guard let put = request("PUT", body: try? JSONSerialization.data(withJSONObject: body)),
              let (_, resp) = try? await URLSession.shared.data(for: put) else { return "No internet, will try again" }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 || code == 201 {
            return "Backed up \(pins.count) pins at \(Date().formatted(date: .omitted, time: .shortened))"
        }
        return code == 401 || code == 403 ? "GitHub refused the key (\(code)). Check it in Back up pins." : "Backup failed (\(code)), will try again"
    }

    // Public file, so restoring needs no key
    static func download() async -> [Camera]? {
        var r = URLRequest(url: raw)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode([Camera].self, from: d)
    }
}

struct BackupView: View {
    @EnvironmentObject var e: Engine
    @State private var key = ""
    @State private var hasKey = Backup.token != nil

    var body: some View {
        List {
            Section("Status") {
                Text(hasKey ? (e.backupStatus.isEmpty ? "Key saved. Pins back up after each change." : e.backupStatus) : "No key yet")
                if hasKey { Button("Back up now") { Task { await e.backupNow() } } }
            }
            Section("Your GitHub key") {
                SecureField(hasKey ? "Paste a new key to replace it" : "Paste your key here", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save key") {
                    Keychain.set("github-token", key.trimmingCharacters(in: .whitespacesAndNewlines))
                    key = ""; hasKey = Backup.token != nil
                    Task { await e.backupNow() }
                }
                .disabled(key.isEmpty)
                if hasKey { Button("Remove key", role: .destructive) { Keychain.set("github-token", nil); hasKey = false } }
            }
            Section("How to make the key (once, on your laptop)") {
                Text("1. On github.com go to Settings > Developer settings > Personal access tokens > Fine-grained tokens > Generate new token.\n2. Name it Camera Alerts. Expiry: 1 year.\n3. Repository access: Only select repositories > camera-alerts.\n4. Permissions > Repository permissions > Contents: Read and write. Nothing else.\n5. Generate, copy the key, send it to your phone, paste it above.")
                    .font(.callout)
            }
        }
        .navigationTitle("Back up pins")
    }
}
