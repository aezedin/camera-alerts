import SwiftUI
import AppIntents

// The signs you can pick when pinning a camera
enum SignKind: String, CaseIterable, AppEnum {
    case noMotor, noLeft, noRight, noEntry, yellowBox, busLane, schoolStreet, pedestrianZone

    var title: String {
        switch self {
        case .noMotor: "No motor vehicles"
        case .noLeft: "No left turn"
        case .noRight: "No right turn"
        case .noEntry: "No entry"
        case .yellowBox: "Yellow box"
        case .busLane: "Bus lane"
        case .schoolStreet: "School street"
        case .pedestrianZone: "Pedestrian zone"
        }
    }
    var typeText: String { self == .yellowBox ? "Yellow box junction" : title }

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Camera type"
    static var caseDisplayRepresentations: [SignKind: DisplayRepresentation] = [
        .noMotor: DisplayRepresentation(title: "no motor vehicles", synonyms: ["no motorway", "no motor", "no cars", "motor vehicles"]),
        .noLeft: DisplayRepresentation(title: "no left turn", synonyms: ["left turn", "no left"]),
        .noRight: DisplayRepresentation(title: "no right turn", synonyms: ["right turn", "no right"]),
        .noEntry: DisplayRepresentation(title: "no entry", synonyms: ["one way"]),
        .yellowBox: DisplayRepresentation(title: "yellow box", synonyms: ["box junction", "yellow box junction"]),
        .busLane: DisplayRepresentation(title: "bus lane", synonyms: ["bus gate", "bus"]),
        .schoolStreet: DisplayRepresentation(title: "school street", synonyms: ["school"]),
        .pedestrianZone: DisplayRepresentation(title: "pedestrian zone", synonyms: ["pedestrian"]),
    ]
}

// Road-sign style picture for each kind
struct SignIcon: View {
    let kind: SignKind
    var size: CGFloat = 72

    var body: some View {
        ZStack {
            switch kind {
            case .noEntry:
                Circle().fill(Color.red)
                RoundedRectangle(cornerRadius: size * 0.04).fill(.white).frame(width: size * 0.62, height: size * 0.17)
            case .yellowBox:
                RoundedRectangle(cornerRadius: size * 0.06).fill(Color.yellow)
                Image(systemName: "xmark").font(.system(size: size * 0.55, weight: .heavy)).foregroundStyle(.black)
            case .busLane:
                RoundedRectangle(cornerRadius: size * 0.08).fill(Color(red: 0, green: 0.35, blue: 0.75))
                Image(systemName: "bus.fill").font(.system(size: size * 0.45)).foregroundStyle(.white)
            default:
                ringed
            }
        }
        .frame(width: size, height: size)
    }

    var ringed: some View {
        ZStack {
            Circle().fill(.white)
            Circle().strokeBorder(Color.red, lineWidth: size * 0.12)
            Image(systemName: symbol).font(.system(size: size * 0.38, weight: .bold)).foregroundStyle(.black)
            if kind == .noLeft || kind == .noRight {
                Rectangle().fill(Color.red).frame(width: size * 0.09, height: size * 0.8).rotationEffect(.degrees(45))
            }
        }
    }

    var symbol: String {
        switch kind {
        case .noMotor: "car.side.fill"
        case .noLeft: "arrow.turn.up.left"
        case .noRight: "arrow.turn.up.right"
        case .schoolStreet: "figure.and.child.holdinghands"
        case .pedestrianZone: "figure.walk"
        default: "camera.fill"
        }
    }
}

extension SignKind {
    init?(typeText t: String) {
        guard let k = SignKind.allCases.first(where: { $0.typeText == t || $0.title == t }) else { return nil }
        self = k
    }
}

// Big buttons, made to be tapped once while the phone is in its holder
struct SignGrid: View {
    var selected: SignKind? = nil
    let pick: (SignKind) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
            ForEach(SignKind.allCases, id: \.self) { k in
                Button { pick(k) } label: {
                    VStack(spacing: 6) {
                        SignIcon(kind: k, size: 64)
                        Text(k.title).font(.headline).foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 112)
                    .background(selected == k ? Color.green.opacity(0.3) : Color.secondary.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }
}

// Pops up right after "Camera here". Closes by itself after 10 seconds, keeping the pin as "Camera".
struct PinSheet: View {
    @EnvironmentObject var e: Engine
    @Environment(\.dismiss) private var dismiss
    let pin: Camera

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("What's the sign?").font(.title2.bold())
                SignGrid { k in e.setKind(pin, k); dismiss() }
                Button("Cancel, it was a mistake", role: .destructive) { e.removePin(pin); e.speak("Cancelled."); dismiss() }
                    .padding(.top, 6)
            }
            .padding()
        }
        .task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            dismiss()
        }
    }
}

// Your pin, when parked: change its sign, see it on the map, move it
struct PinDetailView: View {
    @EnvironmentObject var e: Engine
    let pin: Camera
    var current: Camera { e.pins.first { $0.id == pin.id } ?? pin }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(current.a).font(.title2.bold())
                if let t = current.addedAt {
                    Text("Pinned \(Date(timeIntervalSince1970: t).formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
                NavigationLink { FixMapView(camera: current) } label: {
                    Label("See it on the map / move it", systemImage: "map").font(.headline)
                }
                Text("Sign").font(.headline)
                SignGrid(selected: SignKind(typeText: current.type)) { k in e.setKind(current, k) }
                Button("Delete this pin", role: .destructive) { e.removePin(current) }
            }
            .padding()
        }
        .navigationTitle("Your pin")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// Siri: "Camera here in Camera Alerts", or "Mark no right turn camera in Camera Alerts"
struct CameraHereIntent: AppIntent {
    static var title: LocalizedStringResource = "Camera here"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        await Engine.shared.pinHere()
        return .result(dialog: "Pinned. Pick the sign later in the app.")
    }
}

struct MarkSignIntent: AppIntent {
    static var title: LocalizedStringResource = "Mark camera with sign"
    static var openAppWhenRun = false
    @Parameter(title: "Sign") var kind: SignKind
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        await Engine.shared.pinHere(kind: kind)
        return .result(dialog: IntentDialog(stringLiteral: "Saved, \(kind.title) camera."))
    }
}

struct CameraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: MarkSignIntent(), phrases: [
            "Mark \(\.$kind) camera in \(.applicationName)",
            "\(.applicationName) \(\.$kind)",
            "\(\.$kind) camera in \(.applicationName)",
        ], shortTitle: "Mark camera with sign", systemImageName: "camera.fill")
        AppShortcut(intent: CameraHereIntent(), phrases: [
            "Camera here in \(.applicationName)",
            "Pin camera in \(.applicationName)",
        ], shortTitle: "Camera here", systemImageName: "mappin")
    }
}
