import SwiftUI
import AVFoundation

@main
struct CameraAlertsApp: App {
    @StateObject private var engine = Engine.shared
    var body: some Scene { WindowGroup { ContentView().environmentObject(engine) } }
}

struct ContentView: View {
    @EnvironmentObject var e: Engine
    var councils: [String] { Array(Set(e.cameras.map(\.council))).sorted() }

    var heroColor: Color {
        guard e.running else { return .gray }
        guard let m = e.alertMetres else { return .green }
        return m < e.warnDistance / 2 ? .red : .orange
    }

    func fmt(_ m: Double) -> String { Engine.yardsText(m) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(!e.running ? "Off" : e.alertMetres.map(fmt) ?? "Clear")
                            .font(.system(size: 44, weight: .heavy))
                        Text(!e.running ? "Tap Start to begin" : e.alertText.isEmpty ? "Watching for cameras" : e.alertText)
                            .font(.title3.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .background(heroColor, in: RoundedRectangle(cornerRadius: 20))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)

                    HStack {
                        Button(e.running ? "Stop" : "Start driving") { e.toggle() }
                            .buttonStyle(.borderedProminent).tint(e.running ? .gray : .green)
                        Button("Camera here") { Task { await e.pinHere() } }
                            .buttonStyle(.borderedProminent).tint(.red)
                    }
                    .controlSize(.large)
                    .listRowBackground(Color.clear)
                }

                if !e.ruleText.isEmpty {
                    Section("Road rule here") {
                        Label(e.ruleText, systemImage: "exclamationmark.octagon.fill").foregroundStyle(.red)
                    }
                }

                Section("Nearest cameras") {
                    if e.nearest.isEmpty { Text("Start driving to see them.").foregroundStyle(.secondary) }
                    ForEach(e.nearest, id: \.0.id) { item in
                        let (c, m) = item
                        HStack {
                            VStack(alignment: .leading) {
                                Text(c.name)
                                KindBadge(kind: Kind.of(c))
                                Text("\(c.council)\(c.exact == true ? "" : " · rough position")").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(fmt(m)).bold()
                        }
                    }
                }

                Section {
                    NavigationLink("Fix camera positions") { FixListView() }
                }

                Section("Settings") {
                    Picker("Warn me at", selection: $e.warnDistance) {
                        Text("55 yards").tag(50.0); Text("110 yards").tag(100.0); Text("165 yards").tag(150.0); Text("275 yards").tag(250.0); Text("440 yards (¼ mile)").tag(400.0)
                    }
                    .onChange(of: e.warnDistance) { _ in e.saveSettings() }
                    NavigationLink("Voice") { VoiceView() }
                    NavigationLink("Back up pins to GitHub") { BackupView() }
                    ForEach(councils, id: \.self) { c in
                        Toggle(c, isOn: Binding(
                            get: { !e.offCouncils.contains(c) },
                            set: { on in if on { e.offCouncils.remove(c) } else { e.offCouncils.insert(c) }; e.saveSettings() }))
                    }
                    Text(e.placing ? e.progress : "\(e.cameras.filter { $0.lat != nil }.count) cameras ready (\(e.cameras.filter { $0.exact == true }.count) exact), plus \(e.pins.count) of your pins")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Re-find camera positions") { Task { await e.placeCameras(force: true) } }
                        .disabled(e.placing)
                }

                Section("Your pinned spots") {
                    if e.pins.isEmpty { Text("Tap \"Camera here\" when you pass one.").foregroundStyle(.secondary) }
                    ForEach(e.pins) { p in
                        NavigationLink { PinDetailView(pin: p) } label: {
                            HStack(spacing: 12) {
                                if let k = SignKind(typeText: p.type) { SignIcon(kind: k, size: 40) }
                                else { Image(systemName: "camera.fill").frame(width: 40, height: 40) }
                                VStack(alignment: .leading) {
                                    Text(p.a)
                                    Text(SignKind(typeText: p.type)?.title ?? "Camera, tap to pick the sign")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onDelete { idx in idx.map { e.pins[$0] }.forEach(e.removePin) }
                }

                Section {
                    Text("Camera lists come from council websites. Positions are found from street names, so some may be off by a street. Always follow the road signs.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Camera alerts")
            .sheet(item: $e.pendingPin) { p in PinSheet(pin: p).environmentObject(e) }
        }
    }
}


// Pick the voice; Premium and Enhanced ones sound the most human
struct VoiceView: View {
    @EnvironmentObject var e: Engine
    func quality(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality { case .premium: "Premium"; case .enhanced: "Enhanced"; default: "Basic" }
    }
    var body: some View {
        List {
            Section {
                Text("For the most natural voice, download a Premium one: Settings > Accessibility > Spoken Content > Voices > English, pick a UK voice marked Premium, download it, then come back here and choose it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Voices on this phone (tap to hear)") {
                ForEach(e.voices, id: \.identifier) { v in
                    Button { e.setVoice(v.identifier) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(v.name).foregroundStyle(.primary)
                                Text("\(quality(v)) · \(v.language)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if e.chosenVoice?.identifier == v.identifier { Image(systemName: "checkmark").foregroundStyle(.green) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Voice")
    }
}
