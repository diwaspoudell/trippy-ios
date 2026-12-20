import SwiftUI
import MapKit

struct TripMapView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @State private var position: MapCameraPosition = .automatic
    @State private var selected: String?
    @State private var cat: Category?
    @State private var style = 0
    @State private var editing: EditTarget?
    @State private var detail: IdentifiedString?
    @State private var path = NavigationPath()
    @State private var walkPlanner: WalkStart?
    @State private var shownWalk: String?
    @State private var centered = false

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                map.frame(height: 360)
                list
            }
            .tripChrome("Map")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { HoodView(hoodId: $0, cat: $cat, edit: { editing = $0 }, detail: { detail = IdentifiedString(value: $0) }, walk: { walkPlanner = $0 }) }
            .sheet(item: $editing) { RecordEditor(target: $0) }
            .sheet(item: $detail) { SpotDetailView(spotId: $0.value, edit: { editing = $0 }) }
            .sheet(item: $walkPlanner) { PhotoWalkView(start: $0) { id in shownWalk = id; focusWalk(id) } }
            .onChange(of: selected) { _, id in if let id, store.spot(id) != nil { detail = IdentifiedString(value: id) } }
            .onChange(of: app.mapFocus) { _, f in applyFocus(f) }
            .onAppear { applyFocus(app.mapFocus) }
        }
    }

    // MARK: map

    private var visibleSpots: [Spot] {
        store.spots.filter { store.relevant($0.who) && (cat == nil || $0.cat == cat) && $0.coordinate != nil }
    }

    private var mapStyle: MapStyle {
        switch style {
        case 1: return .hybrid(elevation: .realistic, pointsOfInterest: .including([.publicTransport]))
        case 2: return .standard(emphasis: .muted, pointsOfInterest: .excludingAll)
        default: return .standard(elevation: .realistic, pointsOfInterest: .including([.publicTransport, .museum, .park, .restaurant, .cafe]))
        }
    }

    private var map: some View {
        let walk = shownWalk.flatMap { store.get($0) }.map { WalkData($0) }
        return MapReader { proxy in
            Map(position: $position, selection: $selected) {
                ForEach(store.hoods) { h in
                    Annotation(h.label, coordinate: h.ll!.coordinate, anchor: .center) {
                        Text(h.label).font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.thinMaterial, in: Capsule()).onTapGesture { path.append(h.id) }
                    }
                    .annotationTitles(.hidden)
                }
                ForEach(visibleSpots) { s in
                    Marker(s.name, systemImage: store.isDone(spot: s.id) ? "checkmark" : s.cat.symbol, coordinate: s.coordinate!.coordinate)
                        .tint(store.isDone(spot: s.id) ? .gray : s.cat.color)
                        .tag(s.id)
                }
                if let walk {
                    MapPolyline(coordinates: walk.line.map(\.coordinate)).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    ForEach(Array(walk.stops.enumerated()), id: \.offset) { i, st in
                        Annotation(st.name, coordinate: st.ll.coordinate) {
                            Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white).frame(width: 24, height: 24).background(Circle().fill(Color.accentColor))
                        }
                    }
                }
                UserAnnotation()
            }
            .mapStyle(mapStyle)
            .mapControls { MapUserLocationButton(); MapCompass(); MapScaleView(); MapPitchToggle() }
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).sequenced(before: DragGesture(minimumDistance: 0)).onEnded { v in
                if case .second(true, let drag?) = v, let c = proxy.convert(drag.location, from: .local) {
                    let ll = LatLon(coordinate: c)
                    editing = .new("spot", ["cat": "see", "hood": .string(store.nearestHood(ll)?.id ?? ""), "ll": ll.json, "tags": [], "who": []])
                }
            })
            .overlay(alignment: .top) { filters }
            .overlay(alignment: .bottom) {
                if let walk {
                    HStack {
                        VStack(alignment: .leading) { Text(walk.title).font(.subheadline.bold()); Text(walk.summary).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button { shownWalk = nil } label: { Image(systemName: "xmark.circle.fill").font(.title2) }.foregroundStyle(.secondary)
                    }
                    .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)).padding(8)
                }
            }
        }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("All", nil, cat == nil) { cat = nil }
                ForEach(Category.allCases) { c in chip(c.label, c.symbol, cat == c) { cat = cat == c ? nil : c } }
                Menu {
                    Picker("Map style", selection: $style) { Text("Explore").tag(0); Text("Satellite").tag(1); Text("Quiet").tag(2) }
                } label: { Image(systemName: "map").padding(8).background(.regularMaterial, in: Circle()) }
            }
            .padding(8)
        }
        .sensoryFeedback(.selection, trigger: cat)
    }

    private func chip(_ t: String, _ symbol: String?, _ on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 4) { if let symbol { Image(systemName: symbol) }; Text(t) }
                .font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 6)
                .background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.regularMaterial), in: Capsule())
                .foregroundStyle(on ? Color.white : Color.primary)
        }.buttonStyle(.plain)
    }

    // MARK: list

    private var list: some View {
        let H = store.hoods
        let unfiled = store.spots.filter { s in !H.contains { $0.id == s.hood } && store.relevant(s.who) && (cat == nil || s.cat == cat) }
        let walks = store.list("walk").filter { store.relevant($0.data.list("who")) }
        return List {
            Section {
                Button { walkPlanner = WalkStart(name: "", ll: nil) } label: {
                    Label { VStack(alignment: .leading) { Text("Photo walk").foregroundStyle(Color.primary); Text("Your start, end and time: a walk past the sights worth seeing").font(.caption).foregroundStyle(.secondary) } }
                    icon: { Image(systemName: "figure.walk").foregroundStyle(.tint) }
                }
                ForEach(walks) { w in
                    Button { shownWalk = w.id; focusWalk(w.id) } label: {
                        Label { VStack(alignment: .leading) { Text(w.data.str("title")).foregroundStyle(Color.primary); Text(WalkData(w).summary).font(.caption).foregroundStyle(.secondary) } }
                        icon: { Image(systemName: "figure.walk") }
                    }
                    .swipeActions { Button("Delete", role: .destructive) { app.removeWithUndo(w.id, what: "photo walk") } }
                }
            }
            if H.isEmpty {
                Section {
                    Text("No neighborhoods yet. Add one, or long-press the map to add a place there.").foregroundStyle(.secondary)
                    AskAIButton(question: "For each of our cities (\(store.cities.map { "\($0.name) (\($0.id))" }.joined(separator: ", "))), propose 3 to 5 neighborhoods worth exploring for our interests.", label: "Suggest neighborhoods")
                } header: { SectionHeader(title: "Neighborhoods") { editing = .new("hood", ["r": [85, 85]]) } }
            } else {
                Section {
                    ForEach(H) { h in
                        let c = counts(h)
                        NavigationLink(value: h.id) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack { Text(h.name); Spacer(); Text("\(c.0)/\(c.1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                                ProgressView(value: Double(c.0), total: Double(max(1, c.1))).tint(store.cityColor(h.city))
                            }
                        }
                    }
                } header: { SectionHeader(title: "Neighborhoods") { editing = .new("hood", ["r": [85, 85]]) } }
            }
            if !unfiled.isEmpty {
                Section {
                    ForEach(unfiled) { s in SpotRow(spot: s, detail: { detail = IdentifiedString(value: s.id) }, edit: { editing = $0 }) }
                } header: { Text("Not in a neighborhood") } footer: { Text(H.isEmpty ? "" : "Edit one to file it under a neighborhood.") }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func counts(_ h: Hood) -> (Int, Int) {
        let v = store.spots.filter { $0.hood == h.id && store.relevant($0.who) && (cat == nil || $0.cat == cat) }
        return (v.filter { store.isDone(spot: $0.id) }.count, v.count)
    }

    // MARK: focus

    private func applyFocus(_ f: AppModel.MapFocus?) {
        guard let f else {
            if !centered { centered = true; if let r = startRegion() { position = .region(r) } }
            return
        }
        if let w = f.walk { shownWalk = w; focusWalk(w) }
        else if let s = f.spot.flatMap({ store.spot($0) }), let ll = s.coordinate {
            withAnimation { position = .region(MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: 900, longitudinalMeters: 900)) }
            if store.hood(s.hood) != nil { path = NavigationPath([s.hood]) }
        } else if let h = f.hood.flatMap({ store.hood($0) }), let ll = h.ll {
            withAnimation { position = .region(MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: 3000, longitudinalMeters: 3000)) }
            path = NavigationPath([h.id])
        }
        app.mapFocus = nil
    }

    /// Opens on the city the travellers are in today (or the first stay's city), framing its places.
    private func startRegion() -> MKCoordinateRegion? {
        let today = Day.today
        let leg = store.legs.first { today >= $0.from && today <= $0.to } ?? store.legs.first
        guard let center = store.cityOf(leg?.city ?? "")?.ll ?? store.tripCenter else { return nil }
        let all = store.spots.compactMap(\.coordinate) + store.hoods.compactMap(\.ll)
        let near = all.filter { $0.metres(to: center) < 30000 }
        // No places saved in that city yet: show where the trip's places are instead.
        let pts = near.isEmpty ? all : near
        guard let minLat = pts.map(\.lat).min(), let maxLat = pts.map(\.lat).max(), let minLon = pts.map(\.lon).min(), let maxLon = pts.map(\.lon).max() else {
            return MKCoordinateRegion(center: center.coordinate, latitudinalMeters: 12000, longitudinalMeters: 12000)
        }
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
                                  span: MKCoordinateSpan(latitudeDelta: (maxLat - minLat) * 1.3 + 0.01, longitudeDelta: (maxLon - minLon) * 1.3 + 0.01))
    }

    private func focusWalk(_ id: String) {
        guard let r = store.get(id) else { return }
        let w = WalkData(r)
        let pts = w.line.isEmpty ? w.stops.map(\.ll) : w.line
        guard let minLat = pts.map(\.lat).min(), let maxLat = pts.map(\.lat).max(), let minLon = pts.map(\.lon).min(), let maxLon = pts.map(\.lon).max() else { return }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        withAnimation { position = .region(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: (maxLat - minLat) * 1.5 + 0.004, longitudeDelta: (maxLon - minLon) * 1.5 + 0.004))) }
    }
}

/// A saved photo walk, read from its record.
struct WalkData {
    struct Stop { var name: String; var ll: LatLon; var arrive: Int; var desc: String; var photos: Int; var apple: String }
    var title: String
    var line: [LatLon]
    var stops: [Stop]
    var km: Double
    var minutes: Int
    var budget: Int
    init(_ r: Record) { self.init(json: r.data) }
    init(json d: JSONObject) {
        title = d.str("title")
        line = (d["line"]?.array ?? []).compactMap(\.latLon)
        stops = (d["stops"]?.array ?? []).compactMap(\.object).compactMap { s in
            s.ll().map { Stop(name: s.str("name"), ll: $0, arrive: Int(s.num("arrive") ?? 0), desc: s.str("desc"), photos: Int(s.num("photos") ?? 0), apple: s.str("apple")) }
        }
        km = d.num("km") ?? 0
        minutes = Int(d["minutes"]?["total"]?.double ?? 0)
        budget = Int(d.num("budget") ?? 0)
    }
    var summary: String { "\(stops.count) stop\(stops.count == 1 ? "" : "s") · \(fmtMin(minutes)) · \(String(format: "%.1f", km)) km" }

    /// Opens a stop in Apple Maps: its own place card when Apple knows it, else a pin.
    static func open(_ s: Stop) {
        Task { @MainActor in
            var item: MKMapItem?
            if #available(iOS 18.0, *), !s.apple.isEmpty, let id = MKMapItem.Identifier(rawValue: s.apple) { item = try? await MKMapItemRequest(mapItemIdentifier: id).mapItem }
            (item ?? AppleMaps.pin(s.ll, name: s.name)).openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
        }
    }
}

func fmtMin(_ m: Int) -> String { m >= 60 ? "\(m / 60) h\(m % 60 > 0 ? " \(m % 60) min" : "")" : "\(m) min" }
