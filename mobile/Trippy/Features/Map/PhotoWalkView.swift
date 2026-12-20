import SwiftUI
import MapKit

struct WalkStart: Identifiable { var id = UUID(); var name: String; var ll: LatLon? }

/// Photo walk: from a start to an end in the time you have, past the sights worth seeing.
/// The phone plans it with Apple Maps (sights, ranking and the walking route, see WalkPlanner).
/// Ranking by Wikimedia Commons photo counts, done by Trippy's server, is kept as an option.
struct PhotoWalkView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var start: WalkStart
    var onShow: (String) -> Void

    @State private var from: WalkStart?
    @State private var to: WalkStart?
    @State private var loop = true
    @State private var minutes = 120
    @State private var easy = false
    @State private var busy = false
    @State private var error = ""
    @State private var walk: JSONObject?
    @State private var picking: Pick?
    @State private var saveDay = ""
    @State private var byPhotos = false
    @State private var steps: [String] = []
    enum Pick: String, Identifiable { case from, to; var id: String { rawValue } }

    var body: some View {
        NavigationStack {
            Form {
                if let walk { result(walk) } else { form }
            }
            .navigationTitle("Photo walk").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if walk == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        if busy { ProgressView() } else { Button("Plan") { plan() }.disabled(from == nil) }
                    }
                }
            }
            .sheet(item: $picking) { p in
                WalkPointPicker { w in if p == .from { from = w } else { to = w } }
            }
            .onAppear { if from == nil, start.ll != nil { from = start } }
        }
    }

    @ViewBuilder private var form: some View {
        Section("Start") {
            Button { picking = .from } label: { LabeledContent("From", value: from?.name ?? "Choose") }
        }
        Section {
            Toggle("Back to the start", isOn: $loop)
            if !loop { Button { picking = .to } label: { LabeledContent("To", value: to?.name ?? "Choose") } }
        }
        Section("Time") {
            Stepper("\(fmtMin(minutes))", value: $minutes, in: 30...480, step: 15)
            Picker("Pace", selection: $easy) { Text("Quick stops").tag(false); Text("Easy, longer stops").tag(true) }.pickerStyle(.segmented)
        }
        Section {
            Picker("Choose stops by", selection: $byPhotos) {
                Text("Apple Maps sights").tag(false)
                Text("Photo counts").tag(true)
            }
        } footer: {
            Text(byPhotos
                 ? "Counts geotagged photos on Wikimedia Commons near each spot, online through Trippy. Slower, and the route comes from OpenStreetMap."
                 : "Apple Maps finds landmarks, the old town, monuments, museums and parks within reach, weighs how often they come up and what your group saved, and routes the walk on foot.")
        }
        if busy || !steps.isEmpty {
            Section {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, t in
                    HStack { if busy && i == steps.count - 1 { ProgressView() } else { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }; Text(t).font(.subheadline) }
                }
            }
        }
        if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
    }

    @ViewBuilder private func result(_ w: JSONObject) -> some View {
        let d = WalkData(json: w)
        Section {
            Map {
                MapPolyline(coordinates: d.line.map(\.coordinate)).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                ForEach(Array(d.stops.enumerated()), id: \.offset) { i, s in
                    Annotation(s.name, coordinate: s.ll.coordinate) {
                        Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white).frame(width: 22, height: 22).background(Circle().fill(Color.accentColor))
                    }
                }
            }
            .frame(height: 260).listRowInsets(EdgeInsets())
            Text(d.summary).font(.subheadline.weight(.semibold))
            if w["routed"]?.bool == false { Text("Apple Maps couldn't route part of this walk, so times are estimates and those parts show as straight lines.").font(.caption).foregroundStyle(.secondary) }
        }
        Section("Stops") {
            ForEach(Array(d.stops.enumerated()), id: \.offset) { i, s in
                Button { WalkData.open(s) } label: { VStack(alignment: .leading, spacing: 2) {
                    Text("\(i + 1). \(s.name)").font(.subheadline.weight(.semibold))
                    Text("At \(fmtMin(s.arrive))\(s.photos > 0 ? " · \(s.photos.formatted()) photos taken here" : "")").font(.caption).foregroundStyle(.secondary)
                    if !s.desc.isEmpty { Text(s.desc).font(.caption).foregroundStyle(.secondary) }
                }.foregroundStyle(Color.primary) }
            }
        }
        Section {
            Button { save(show: true) } label: { Label("Save and show on the map", systemImage: "map") }
            if let t = store.tripInfo, t.hasDates {
                Picker("Add to a day", selection: $saveDay) {
                    Text("Not on a day").tag("")
                    ForEach(Day.days(t.start, t.end), id: \.self) { Text(Day.fmt($0)).tag($0) }
                }
            }
            Button { openInMaps(d) } label: { Label("Walk to the first stop in Apple Maps", systemImage: "figure.walk") }
            Button("Change the walk") { walk = nil }
        }
    }

    private func plan() {
        guard let from, let fll = from.ll else { return }
        let end = loop ? nil : to?.ll
        if !loop && end == nil { error = "Choose where the walk ends, or pick Back to the start."; return }
        busy = true; error = ""; steps = []
        Task {
            do {
                let taste = store.walkTaste()
                if byPhotos {
                    steps = ["Count photos on Wikimedia Commons. A new area can take half a minute."]
                    var body: JSONObject = ["op": "photowalk", "start": fll.json, "end": end?.json ?? .null, "minutes": .number(Double(minutes)), "pace": .string(easy ? "easy" : "quick")]
                    body["saved"] = .array(taste.0.map { ["id": "", "name": .string($0.name), "ll": $0.ll.json, "bonus": .number($0.bonus)] }); body["avoid"] = .array(taste.1.map(\.json))
                    let out = try await store.api("places", .object(body))
                    if let w = out["walk"]?.object { walk = w } else { error = out["error"]?.string ?? "No walk found." }
                } else {
                    let o = WalkPlanner.Options(start: fll, end: end, minutes: minutes, easy: easy, saved: taste.0, avoid: taste.1)
                    walk = try await WalkPlanner.plan(o) { title, _ in
                        if !title.isEmpty { await MainActor.run { steps.append(title) } }
                    }
                }
            } catch { self.error = error.localizedDescription }
            busy = false; steps = []
        }
    }

    private func save(show: Bool) {
        guard let w = walk, let from else { return }
        let loopW = w["loop"]?.bool ?? loop
        var rec: JSONObject = w
        rec["title"] = .string("\(from.name)\(loopW ? " loop" : " to \(to?.name ?? "end")")")
        rec["from"] = ["name": .string(from.name), "ll": w["start"] ?? .null]
        rec["to"] = ["name": .string(loopW ? from.name : to?.name ?? "End"), "ll": w["end"] ?? .null]
        rec["stops"] = .array((w["stops"]?.array ?? []).compactMap(\.object).map { s in
            var t = s; t["desc"] = .string(String(s.str("desc").prefix(70))); t["key"] = nil
            if let a = s["also"]?.array { t["also"] = .array(Array(a.prefix(2))) }
            return .object(t)
        })
        for k in ["considered", "pool", "notCounted", "fresh", "skipped", "sources", "start", "end", "reachKm", "debug"] { rec[k] = nil }
        // Shared records are capped at 16 kB: thin the line until it fits.
        while (try? JSONEncoder().encode(rec).count) ?? 0 > 15000, let line = rec["line"]?.array, line.count > 40 {
            rec["line"] = .array(line.enumerated().filter { $0.offset % 2 == 0 || $0.offset == line.count - 1 }.map(\.element))
        }
        let v = store.viewAs
        rec["who"] = .list(v.isEmpty ? [] : [v]); rec["order"] = .number((Date().timeIntervalSince1970 * 1000).rounded())
        let id = TripStore.newId("walk")
        store.put(id, kind: "walk", data: rec)
        if Day.ok(saveDay) {
            store.put(TripStore.newId("plan"), kind: "plan", data: ["date": .string(saveDay), "time": "", "title": rec["title"] ?? "Photo walk", "kind": "note", "walk": .string(id),
                                                                    "who": rec["who"] ?? [], "order": .number((Date().timeIntervalSince1970 * 1000).rounded())])
        }
        dismiss()
        if show { onShow(id) }
    }

    private func openInMaps(_ d: WalkData) {
        guard let from = from?.ll else { return }
        let items = [AppleMaps.pin(from, name: "Start")] + d.stops.prefix(1).map { AppleMaps.pin($0.ll, name: $0.name) }
        MKMapItem.openMaps(with: items, launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}

/// Start or end of a walk: where you are now, a saved place, or any place in Apple Maps.
struct WalkPointPicker: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var picked: (WalkStart) -> Void
    @State private var searching = false
    @State private var locating = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        locating = true
                        Task {
                            if let ll = await LocationService.shared.current() { picked(WalkStart(name: "Where you are", ll: ll)); dismiss() }
                            locating = false
                        }
                    } label: { HStack { Label("Where I am now", systemImage: "location.fill"); if locating { Spacer(); ProgressView() } } }
                    Button { searching = true } label: { Label("Search Apple Maps", systemImage: "magnifyingglass") }
                }
                Section("Saved places") {
                    ForEach(store.spots.filter { $0.coordinate != nil }) { s in
                        Button(s.name) { picked(WalkStart(name: s.name, ll: s.coordinate)); dismiss() }
                    }
                }
                Section("Neighborhoods") {
                    ForEach(store.hoods) { h in Button(h.name) { picked(WalkStart(name: h.name, ll: h.ll)); dismiss() } }
                }
            }
            .navigationTitle("Choose a point").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(isPresented: $searching) {
                PlaceSearchSheet(near: store.tripCenter) { item in
                    picked(WalkStart(name: item.name ?? "Place", ll: LatLon(coordinate: item.placemark.coordinate))); dismiss()
                }
            }
        }
    }
}

extension TripStore {
    /// For a walk: places the group saved count extra (loved ones most); places turned down stay off it.
    func walkTaste() -> ([WalkPlanner.Saved], [LatLon]) {
        let v = viewAs
        let ps = v.isEmpty ? people.map(\.id) : Array(resolve([v]))
        var saved: [WalkPlanner.Saved] = [], avoid: [LatLon] = []
        for s in spots where relevant(s.who) && !isDone(spot: s.id) {
            guard let ll = s.coordinate else { continue }
            var up = 0, down = 0
            for p in ps { let x = get(tasteId(p, s.id))?.data.num("v") ?? 0; if x == 1 { up += 1 } else if x == -1 { down += 1 } }
            if down > 0 && up == 0 { avoid.append(ll); continue }
            if s.cat == .see || up > 0 { saved.append(.init(name: s.name, ll: ll, bonus: up > 0 ? 2.5 : 1)) }
        }
        return (Array(saved.prefix(200)), Array(avoid.prefix(200)))
    }
}
