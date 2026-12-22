import SwiftUI

// Plain-English camera type, worked out from the council's wording or code
struct Kind {
    let label: String
    let icon: String
    let color: Color

    static func of(_ c: Camera) -> Kind { of(text: c.type + " " + c.council) }

    static func of(text raw: String) -> Kind {
        let t = raw.lowercased()
        func has(_ s: String...) -> Bool { s.contains { t.contains($0) } }
        if has("pedestrian zone") {
            return Kind(label: "Pedestrian zone", icon: "figure.walk", color: .orange)
        }
        if has("school street", " 53", "53j") || t.hasPrefix("53") {
            return Kind(label: "School street / pedestrian zone", icon: "figure.and.child.holdinghands", color: .orange)
        }
        if has("box junction", "31j") || t.hasPrefix("31") {
            return Kind(label: "Yellow box junction", icon: "square.grid.3x3.fill", color: .yellow)
        }
        if has("bus lane", "bus gate", "buses only", "34j") || t.hasPrefix("34") {
            return Kind(label: "Bus lane / bus gate", icon: "bus.fill", color: .red)
        }
        if has("no motor", "vehicle ban", "prohibition on certain types", "52j", "52m", "low traffic", "clean air", "timed closure", "access only")
            || t.hasPrefix("52") {
            return Kind(label: "No motor vehicles", icon: "car.side.fill", color: .purple)
        }
        if has("left turn") {
            return Kind(label: "No left turn", icon: "arrow.turn.up.left", color: .pink)
        }
        if has("right turn") {
            return Kind(label: "No right turn", icon: "arrow.turn.up.right", color: .pink)
        }
        if has("banned turn", "prohibited turn", "don't turn", "restricted turn", "turning", "50j", "32j", "u-turn")
            || t.hasPrefix("50") || t.hasPrefix("32") {
            return Kind(label: "Banned turn", icon: "arrow.turn.up.right", color: .pink)
        }
        if has("no entry", "51j", "one-way", "one way") || t.hasPrefix("51") {
            return Kind(label: "No entry", icon: "minus.circle.fill", color: .red)
        }
        if has("school", "hospital", "48j") {
            return Kind(label: "School keep-clear / stopping", icon: "parkingsign.circle", color: .orange)
        }
        if has("weight", "goods vehicle") {
            return Kind(label: "Lorry weight limit", icon: "truck.box.fill", color: .gray)
        }
        return Kind(label: "Camera, type unknown", icon: "camera.fill", color: .gray)
    }
}

struct KindBadge: View {
    let kind: Kind
    var body: some View {
        Label(kind.label, systemImage: kind.icon)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(kind.color.opacity(0.25), in: Capsule())
            .foregroundStyle(kind.color == .yellow ? Color.primary : kind.color)
    }
}
