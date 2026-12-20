import SwiftUI
import MapKit

/// Trippy's one screen: the map, and over it a sheet with the trip, day by day.
/// Without a trip the sheet asks one thing, "Where to?". With one, the days fill themselves in
/// from Apple Maps; swipe a stop for something else, or say what to change.
struct JourneyView: View {
    @Environment(AppModel.self) private var app
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var detent: PresentationDetent = .fraction(0.5)
    @State private var day: String?

    var body: some View {
        Map(position: $position) {
            UserAnnotation()
            if let store = app.store, let c = app.curator {
                let plan = Journey.plan(store, c)
                if let d = plan.first(where: { $0.id == day }) ?? plan.first {
                    MapPolyline(coordinates: d.stops.map(\.pick.ll.coordinate))
                        .stroke(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round, dash: [2, 7]))
                    ForEach(Array(d.stops.enumerated()), id: \.element.id) { i, s in
                        Annotation(s.pick.name, coordinate: s.pick.ll.coordinate) {
                            ZStack {
                                Circle().fill(s.slot == .lunch || s.slot == .dinner ? Color.orange : Color.accentColor).frame(width: 26, height: 26)
                                if s.slot == .lunch || s.slot == .dinner { Image(systemName: "fork.knife").font(.caption2.bold()).foregroundStyle(.white) }
                                else { Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white) }
                            }
                            .shadow(radius: 2)
                        }
                    }
                }
            }
        }
        .mapControls { MapUserLocationButton(); MapCompass() }
        .ignoresSafeArea()
        .sheet(isPresented: .constant(true)) {
            JourneySheet(day: $day, detent: $detent) { ll in
                withAnimation { position = .region(MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: 2600, longitudinalMeters: 2600)) }
            }
            .environment(app)
            .presentationDetents([.height(120), .fraction(0.5), .large], selection: $detent)
            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.5)))
            .presentationContentInteraction(.scrolls)
            .interactiveDismissDisabled()
        }
        .onChange(of: day) { _, _ in focusDay() }
        .task(id: app.store?.trip.id) {
            focusDay()
            // Open at half height so the day's route shows on the map above.
            try? await Task.sleep(for: .milliseconds(500)); detent = .fraction(0.5)
        }
    }

    private func focusDay() {
        guard let store = app.store, let c = app.curator else { return }
        let plan = Journey.plan(store, c)
        guard let d = plan.first(where: { $0.id == day }) ?? plan.first, !d.stops.isEmpty else {
            if let ll = Curator.focus(store)?.0 { position = .region(MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: 5000, longitudinalMeters: 5000)) }
            return
        }
        let lats = d.stops.map(\.pick.ll.lat), lons = d.stops.map(\.pick.ll.lon)
        let centre = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2 - (lats.max()! - lats.min()!) * 0.35, longitude: (lons.min()! + lons.max()!) / 2)
        withAnimation { position = .region(MKCoordinateRegion(center: centre, span: MKCoordinateSpan(latitudeDelta: max(0.01, (lats.max()! - lats.min()!) * 2.4), longitudeDelta: max(0.01, (lons.max()! - lons.min()!) * 1.6)))) }
    }
}

/// The plan shown: built from the curator's picks and the traveller's wishes, minus what they swapped out.
@MainActor
enum Journey {
    static func wishesKey(_ s: TripStore) -> String { "wishes-\(s.trip.id)" }
    static func wishes(_ s: TripStore) -> Wishes {
        (UserDefaults.standard.data(forKey: wishesKey(s))).flatMap { try? JSONDecoder().decode(Wishes.self, from: $0) } ?? Wishes()
    }
    static func save(_ w: Wishes, _ s: TripStore) { UserDefaults.standard.set(try? JSONEncoder().encode(w), forKey: wishesKey(s)) }
    static func skipped(_ s: TripStore) -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: "skip-\(s.trip.id)") ?? []) }
    static func skip(_ id: String, _ s: TripStore) { UserDefaults.standard.set(Array(skipped(s).union([id])), forKey: "skip-\(s.trip.id)") }

    static func plan(_ s: TripStore, _ c: Curator) -> [DayPlan] {
        let skip = skipped(s)
        let sights = (c.pool[.see] ?? c.picks[.see] ?? []).filter { !skip.contains($0.id) }
        let food = (c.pool[.eat] ?? c.picks[.eat] ?? []).filter { !skip.contains($0.id) }
        return ItineraryBuilder.build(days: ItineraryBuilder.days(s), sights: sights, food: food, wishes: wishes(s))
    }
}

struct JourneySheet: View {
    @Environment(AppModel.self) private var app
    @Binding var day: String?
    @Binding var detent: PresentationDetent
    var focus: (LatLon) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if let store = app.store, let c = app.curator { TripSheet(store: store, curator: c, day: $day, detent: $detent, focus: focus).environment(store) }
                else { WhereTo(detent: $detent) }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        // The journey's own sheet is up, so what it opens is presented from here.
        .sheet(isPresented: Binding(get: { app.showJoin }, set: { app.showJoin = $0 })) { JoinView().environment(app) }
        .sheet(isPresented: Binding(get: { app.showSettings && app.store != nil }, set: { app.showSettings = $0 })) {
            if let s = app.store { SettingsView().environment(s).environment(app) }
        }
    }
}

/// No trip yet: one question.
struct WhereTo: View {
    @Environment(AppModel.self) private var app
    @Binding var detent: PresentationDetent
    @State private var query = ""
    @State private var results: [AppleMaps.CityResult] = []
    @State private var busy = false
    @FocusState private var typing: Bool

    var body: some View {
        List {
            Text("Where to?").font(.system(.largeTitle, design: .serif, weight: .bold))
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 18, leading: 20, bottom: 0, trailing: 20))
            Section {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("A city, a town, a place", text: $query).font(.title3).focused($typing).submitLabel(.search)
                    if busy { ProgressView() }
                }
                .padding(.vertical, 6)
            } footer: {
                if query.isEmpty { Text("Trippy plans the days for you with Apple Maps. You can change anything by swiping or just saying it.") }
            }
            if query.isEmpty {
                Button { Task { await here() } } label: { Label("Where I am now", systemImage: "location.fill") }
                Button { app.showJoin = true } label: { Label("Join a friend's trip", systemImage: "person.2") }
            }
            ForEach(results) { c in
                Button { start(c) } label: {
                    VStack(alignment: .leading) { Text(c.name).foregroundStyle(Color.primary); Text(c.region).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .onChange(of: typing) { _, t in if t { detent = .large } }
        .task(id: query) {
            guard query.count > 1 else { results = []; return }
            try? await Task.sleep(for: .milliseconds(250))
            results = (try? await AppleMaps.searchCities(query)) ?? []
        }
    }

    private func here() async {
        busy = true; defer { busy = false }
        guard let ll = await LocationService.shared.current() else { app.say("Trippy couldn't get your location. Type a place instead."); return }
        let pm = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: ll.lat, longitude: ll.lon)).first
        start(AppleMaps.CityResult(name: pm?.locality ?? "Here", region: pm?.country ?? "", country: (pm?.isoCountryCode ?? "").uppercased(), ll: ll))
    }
    private func start(_ c: AppleMaps.CityResult) {
        typing = false; busy = true
        Task {
            if let e = await app.startTrip(c) { app.say(e) }
            busy = false; detent = .fraction(0.5)
        }
    }
}

/// With a trip: its days, filling in, and a line to say what to change.
struct TripSheet: View {
    @Environment(AppModel.self) private var app
    let store: TripStore
    let curator: Curator
    @Binding var day: String?
    @Binding var detent: PresentationDetent
    var focus: (LatLon) -> Void
    @State private var say = ""
    @State private var card: Pick?
    @State private var panel: AppTab?
    @State private var tick = 0

    var body: some View {
        let plan = Journey.plan(store, curator)
        let current = plan.first { $0.id == day } ?? plan.first
        VStack(spacing: 0) {
            header(plan)
            // Swipe sideways between days; each day is its own list.
            TabView(selection: Binding(get: { day ?? plan.first?.id ?? "" }, set: { day = $0 })) {
                ForEach(plan) { d in
                    dayPage(d, base: d.id == plan.first?.id).tag(d.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .id(tick)
            changeBar
        }
        .sensoryFeedback(.selection, trigger: day)
        .sensoryFeedback(.impact(weight: .light), trigger: tick)
        .placeCard($card)
        .sheet(item: $panel) { p in
            Group {
                switch p {
                case .money: ExpensesView()
                case .people: PeopleView()
                case .book: BookView()
                case .ask: NavigationStack { AskView() }
                default: TripTabs(store: store)
                }
            }
            .environment(store).environment(app)
        }
        .task(id: store.cities.map(\.id).joined()) { await curator.refresh(store) }
    }

    @ViewBuilder private func dayPage(_ current: DayPlan, base: Bool) -> some View {
        List {
            if current.stops.isEmpty {
                HStack(spacing: 10) { ProgressView(); Text(curator.stage[.see] ?? "Finding the best of \(curator.centreName.isEmpty ? "the city" : curator.centreName) in Apple Maps").foregroundStyle(.secondary) }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if base, let stay = (curator.picks[.stay] ?? []).first, !store.legs.contains(where: { !$0.where_.isEmpty }) {
                Button { card = stay } label: { StopRow(stop: Stop(pick: stay, slot: .morning), index: nil, note: "Suggested base · \(stay.area.isEmpty ? stay.why : stay.area)", last: true) }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .swipeActions(edge: .leading) { Button { _ = curator.keep(stay, store); app.say("\(stay.name) is your stay.") } label: { Label("Stay here", systemImage: "bed.double") }.tint(.green) }
                    .swipeActions { Button { curator.remove(stay, why: nil, store) } label: { Label("Other", systemImage: "arrow.triangle.2.circlepath") }.tint(.indigo) }
            }
            ForEach(Slot.allCases, id: \.self) { slot in
                let stops = current.stops.filter { $0.slot == slot }
                if !stops.isEmpty {
                    Text(slot.label.uppercased()).font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
                        .padding(.top, 6).listRowBackground(Color.clear).listRowSeparator(.hidden)
                    ForEach(stops) { s in
                        let i = (current.stops.firstIndex(of: s) ?? 0)
                        Button { card = s.pick; focus(s.pick.ll) } label: {
                            StopRow(stop: s, index: i + 1, note: nil, last: i == current.stops.count - 1)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                        .transition(.asymmetric(insertion: .push(from: .trailing), removal: .opacity))
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { swap(s) } label: { Label("Something else", systemImage: "arrow.triangle.2.circlepath") }.tint(.indigo)
                        }
                        .swipeActions(edge: .leading) {
                            Button { _ = curator.keep(s.pick, store); app.say("Saved \(s.pick.name).") } label: { Label("Save", systemImage: "heart") }.tint(.pink)
                        }
                        .contextMenu {
                            Button { swap(s) } label: { Label("Something else", systemImage: "arrow.triangle.2.circlepath") }
                            Button { _ = curator.keep(s.pick, store) } label: { Label("Save", systemImage: "heart") }
                            Button { AppleMaps.pin(s.pick.ll, name: s.pick.name).openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking]) } label: { Label("Walk there", systemImage: "figure.walk") }
                        } preview: { StopPreview(pick: s.pick) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .animation(.snappy, value: current.stops.map(\.id))
    }

    private func header(_ plan: [DayPlan]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    Button { panel = .ask } label: { Label("Ask the planner", systemImage: "sparkles") }
                    Button { panel = .money } label: { Label("Money", systemImage: "creditcard") }
                    Button { panel = .people } label: { Label("Who's going", systemImage: "person.2") }
                    Button { panel = .book } label: { Label("Bookings", systemImage: "checklist") }
                    Button { panel = .plan } label: { Label("Everything on this trip", systemImage: "list.bullet") }
                    Divider()
                    Button { app.showSettings = true } label: { Label("Settings", systemImage: "gear") }
                    Button { app.newTrip() } label: { Label("New trip", systemImage: "plus") }
                } label: {
                    HStack(spacing: 4) {
                        Text(store.tripInfo?.title ?? "Your trip").font(.system(.title, design: .serif, weight: .bold)).foregroundStyle(Color.primary).lineLimit(1)
                        Image(systemName: "chevron.down.circle.fill").symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !curator.working.isEmpty { ProgressView() }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(plan) { d in
                        let on = d.id == (day ?? plan.first?.id)
                        Button { withAnimation(.snappy) { day = d.id } } label: {
                            Text(d.label).font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.tertiary), in: Capsule())
                                .foregroundStyle(on ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 4)
    }

    private var changeBar: some View {
        HStack(spacing: 10) {
            TextField("Change anything, like “slower mornings”", text: $say, axis: .vertical)
                .lineLimit(1...3)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .submitLabel(.send).onSubmit(change)
            if !say.isEmpty {
                Button(action: change) { Image(systemName: "arrow.up.circle.fill").font(.title).imageScale(.large) }.accessibilityLabel("Change the plan")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    private func change() {
        let text = say.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        say = ""
        var w = Journey.wishes(store)
        if let did = w.apply(text) {
            Journey.save(w, store); tick += 1
            app.say("Replanned: \(did).")
        } else {
            // Anything else goes to the planner, which works on it in the background.
            app.startInBackground(text)
        }
    }

    private func swap(_ s: Stop) {
        Journey.skip(s.pick.id, store)
        withAnimation { tick += 1 }
    }
}

struct StopRow: View {
    let stop: Stop
    let index: Int?
    let note: String?
    var last = false
    @State private var image: UIImage?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            // The day as a line: a numbered dot per stop, joined to the next.
            VStack(spacing: 0) {
                ZStack {
                    Circle().fill(stop.slot == .lunch || stop.slot == .dinner ? Color.orange : Color.accentColor).frame(width: 24, height: 24)
                    if let index, stop.slot != .lunch, stop.slot != .dinner { Text("\(index)").font(.caption.weight(.bold)).foregroundStyle(.white) }
                    else { Image(systemName: stop.slot == .lunch || stop.slot == .dinner ? "fork.knife" : "bed.double.fill").font(.caption2.weight(.bold)).foregroundStyle(.white) }
                }
                if !last { Rectangle().fill(.quaternary).frame(width: 2).frame(maxHeight: .infinity).padding(.top, 4) }
            }
            .frame(width: 24)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(stop.pick.name).font(.headline).lineLimit(2)
                        Text(note ?? [stop.pick.kind, stop.pick.area].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.fill.tertiary)
                        if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
                        else { Image(systemName: stop.pick.shelf.symbol).font(.title3).foregroundStyle(.tint.opacity(0.6)) }
                    }
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                if let w = stop.walk, w > 0, !last {
                    Label("\(w) min walk to the next stop", systemImage: "figure.walk").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 10)
        }
        .contentShape(Rectangle())
        .task(id: stop.pick.id) { let i = await StopImages.image(for: stop.pick); withAnimation(.easeOut(duration: 0.25)) { image = i } }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Apple's place card. Swipe left for something else, right to save.")
    }
}

/// What a long press shows: Apple's street-level view of the place.
struct StopPreview: View {
    let pick: Pick
    @State private var scene: MKLookAroundScene?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let scene { LookAroundPreview(initialScene: scene, allowsNavigation: false, showsRoadLabels: false).frame(width: 320, height: 200) }
            else { Rectangle().fill(.fill.tertiary).frame(width: 320, height: 200).overlay { Image(systemName: pick.shelf.symbol).font(.largeTitle).foregroundStyle(.tint) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(pick.name).font(.headline)
                Text([pick.kind, pick.area].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
            }.padding(14)
        }
        .frame(width: 320)
        .task { scene = try? await MKLookAroundSceneRequest(coordinate: pick.ll.coordinate).scene }
    }
}

extension AppTab: Identifiable { public var id: String { rawValue } }
