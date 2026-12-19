import SwiftUI

@main
struct CameraAlertsApp: App {
    @StateObject private var engine = Engine()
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

    func fmt(_ m: Double) -> String { m < 1000 ? "\(Int(m)) m" : String(format: "%.1f km", m / 1000) }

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
                        Button("Camera here") { e.pinHere() }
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
                    Button("Test alert: tap, then lock your phone") { e.testAlert() }
                }

                Section("Settings") {
                    Picker("Warn me at", selection: $e.warnDistance) {
                        Text("150 m").tag(150.0); Text("250 m").tag(250.0); Text("400 m").tag(400.0)
                    }
                    .onChange(of: e.warnDistance) { _ in e.saveSettings() }
                    ForEach(councils, id: \.self) { c in
                        Toggle(c, isOn: Binding(
                            get: { !e.offCouncils.contains(c) },
                            set: { on in if on { e.offCouncils.remove(c) } else { e.offCouncils.insert(c) }; e.saveSettings() }))
                    }
                    Text(e.progress).font(.caption).foregroundStyle(.secondary)
                    Button("Re-find camera positions") { Task { await e.placeCameras(force: true) } }
                        .disabled(e.placing)
                }

                Section("Your pinned spots") {
                    if e.pins.isEmpty { Text("Tap \"Camera here\" when you pass one.").foregroundStyle(.secondary) }
                    ForEach(e.pins) { p in Text(p.name) }
                        .onDelete { idx in idx.map { e.pins[$0] }.forEach(e.removePin) }
                }

                Section {
                    Text("Camera lists come from council websites. Positions are found from street names, so some may be off by a street. Always follow the road signs.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Camera alerts")
        }
    }
}
