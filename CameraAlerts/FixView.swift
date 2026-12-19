import SwiftUI
import MapKit

// List of every camera, rough ones first, so you can put each one in its exact spot
struct FixListView: View {
    @EnvironmentObject var e: Engine
    @State private var search = ""

    var shown: [Camera] {
        let all = e.allCameras.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.council.localizedCaseInsensitiveContains(search) }
        return all.sorted { ($0.exact == true ? 1 : 0, $0.council) < ($1.exact == true ? 1 : 0, $1.council) }
    }

    var body: some View {
        List(shown) { c in
            NavigationLink { FixMapView(camera: c) } label: {
                VStack(alignment: .leading) {
                    Text(c.name)
                    KindBadge(kind: Kind.of(c))
                    Text("\(c.council) · \(c.lat == nil ? "not placed" : c.exact == true ? "exact" : "rough, needs fixing")")
                        .font(.caption).foregroundStyle(c.exact == true ? Color.secondary : Color.orange)
                }
            }
            .swipeActions { Button("Here") { e.moveHere(c) }.tint(.red) }
        }
        .searchable(text: $search, prompt: "Street or council")
        .navigationTitle("Fix positions")
    }
}

// Map: tap exactly where the camera is, then Save
struct FixMapView: View {
    @EnvironmentObject var e: Engine
    @Environment(\.dismiss) private var dismiss
    let camera: Camera
    @State private var spot: CLLocationCoordinate2D?
    @State private var pos: MapCameraPosition = .userLocation(fallback: .automatic)

    var body: some View {
        VStack(spacing: 0) {
            MapReader { proxy in
                Map(position: $pos) {
                    if let s = spot ?? camera.location?.coordinate {
                        Marker(camera.name, systemImage: "camera.fill", coordinate: s).tint(.red)
                        MapCircle(center: s, radius: e.warnDistance).foregroundStyle(.red.opacity(0.12))
                    }
                    UserAnnotation()
                }
                .mapStyle(.hybrid)
                .onTapGesture { p in if let c = proxy.convert(p, from: .local) { spot = c } }
            }
            VStack(spacing: 10) {
                Text("Tap the exact spot where the camera is. The circle shows where you'll get warned.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Use where I am") { e.moveHere(camera); dismiss() }
                        .buttonStyle(.bordered)
                    Button("Save") {
                        if let s = spot { e.move(camera, lat: s.latitude, lon: s.longitude) }
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(spot == nil)
                }
                .controlSize(.large)
            }
            .padding()
        }
        .navigationTitle(camera.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let l = camera.location?.coordinate {
                pos = .region(MKCoordinateRegion(center: l, latitudinalMeters: 600, longitudinalMeters: 600))
            }
        }
    }
}
