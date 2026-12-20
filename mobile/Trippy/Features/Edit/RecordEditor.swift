import SwiftUI
import MapKit

/// What to edit: an existing record, or a new one of `kind` with some starting values.
struct EditTarget: Identifiable {
    var id = UUID()
    var recordId: String?
    var kind: String
    var defaults: JSONObject = [:]
    static func edit(_ r: Record) -> EditTarget { EditTarget(recordId: r.id, kind: r.kind) }
    static func new(_ kind: String, _ defaults: JSONObject = [:]) -> EditTarget { EditTarget(recordId: nil, kind: kind, defaults: defaults) }
}

struct Field: Identifiable {
    enum Kind {
        case text(max: Int?), textarea, select([(String, String)]), who(everyone: Bool), date(optional: Bool), time
        case toggle, link, location, place(cities: Bool), tags, size
    }
    var id: String { name }
    var name: String
    var label: String
    var kind: Kind
    var required = false
    var hint = ""
}

@MainActor
enum Forms {
    static let titles: [String: String] = ["city": "city", "spot": "place", "hood": "neighborhood", "task": "task", "leg": "stay", "plan": "plan item",
                                           "callout": "note", "wish": "idea", "diet": "diet card", "person": "traveller", "group": "pair", "trip": "trip"]

    static func fields(_ kind: String, _ s: TripStore) -> [Field] {
        let hoodOpts = [("", "None")] + s.hoods.map { ($0.id, $0.name) }
        switch kind {
        case "spot":
            let jp = s.tripCountries.contains("JP") || s.spots.contains { $0.tags.contains("dashi") || $0.tags.contains("chicken") }
            _ = jp
            return [Field(name: "place", label: "Real place", kind: .place(cities: false)),
                    Field(name: "name", label: "Name", kind: .text(max: 120), required: true),
                    Field(name: "note", label: "Note", kind: .textarea),
                    Field(name: "cat", label: "Category", kind: .select(Category.allCases.map { ($0.rawValue, $0.label) })),
                    Field(name: "hood", label: "Neighborhood", kind: .select(hoodOpts)),
                    Field(name: "who", label: "Who it's for", kind: .who(everyone: true)),
                    Field(name: "tags", label: "Tags", kind: .tags),
                    Field(name: "ll", label: "Location", kind: .location, hint: "Set by the real place, or pick it on the map"),
                    Field(name: "short", label: "Short map label", kind: .text(max: 40), hint: "Optional")]
        case "hood":
            return [Field(name: "name", label: "Name", kind: .text(max: 120), required: true),
                    Field(name: "short", label: "Short map label", kind: .text(max: 40), hint: "Optional"),
                    Field(name: "gw", label: "Timing tip", kind: .textarea, hint: "Crowds, best time to go"),
                    Field(name: "city", label: "City", kind: .select([("", "None")] + s.cities.map { ($0.id, $0.name) })),
                    Field(name: "ll", label: "Centre", kind: .location, required: true)]
        case "task":
            return [Field(name: "text", label: "Task", kind: .textarea, required: true),
                    Field(name: "group", label: "Section", kind: .select(TASK_GROUPS)),
                    Field(name: "owner", label: "Who handles it", kind: .who(everyone: true)),
                    Field(name: "date", label: "Bookings open on", kind: .date(optional: true)),
                    Field(name: "optional", label: "Optional", kind: .toggle),
                    Field(name: "link", label: "Link", kind: .link)]
        case "leg":
            return [Field(name: "from", label: "From", kind: .date(optional: false), required: true),
                    Field(name: "to", label: "To", kind: .date(optional: false), required: true),
                    Field(name: "who", label: "Who", kind: .who(everyone: true)),
                    Field(name: "city", label: "City", kind: .select(s.cities.map { ($0.id, $0.name) } + [("other", "Elsewhere")])),
                    Field(name: "where", label: "Details", kind: .textarea),
                    Field(name: "approx", label: "End date is approximate", kind: .toggle)]
        case "plan":
            return [Field(name: "date", label: "Day", kind: .date(optional: false), required: true),
                    Field(name: "time", label: "Time", kind: .time),
                    Field(name: "title", label: "What", kind: .text(max: nil), required: true),
                    Field(name: "kind", label: "Type", kind: .select([("note", "Note"), ("meal", "Meal"), ("booking", "Booking"), ("travel", "Travel"), ("bday", "Celebration")])),
                    Field(name: "spot", label: "Place", kind: .select([("", "None")] + s.spots.map { ($0.id, $0.name + (s.hood($0.hood).map { " · " + $0.label } ?? "")) })),
                    Field(name: "who", label: "Who", kind: .who(everyone: true))]
        case "callout":
            return [Field(name: "title", label: "Title", kind: .text(max: nil), required: true),
                    Field(name: "body", label: "Details", kind: .textarea),
                    Field(name: "link", label: "Link", kind: .link)]
        case "wish":
            return [Field(name: "text", label: "Idea", kind: .textarea, required: true), Field(name: "who", label: "Who wants this", kind: .who(everyone: true))]
        case "diet":
            return [Field(name: "title", label: "Title", kind: .text(max: nil), required: true),
                    Field(name: "diet", label: "For diet", kind: .select([("", "Anyone")] + DIETS.filter { $0.0 != "any" })),
                    Field(name: "ja", label: "In the local language", kind: .textarea, required: true),
                    Field(name: "en", label: "English", kind: .textarea)]
        case "person":
            return [Field(name: "name", label: "Name", kind: .text(max: 60), required: true),
                    Field(name: "diet", label: "Diet", kind: .select(DIETS)),
                    Field(name: "note", label: "Allergies or other needs", kind: .text(max: 200), hint: "Optional")]
        case "group":
            return [Field(name: "members", label: "Who", kind: .who(everyone: false)),
                    Field(name: "name", label: "Name", kind: .text(max: 60), hint: "Optional, e.g. a couple's names")]
        case "city":
            return [Field(name: "place", label: "Find the city", kind: .place(cities: true)), Field(name: "name", label: "Name", kind: .text(max: 80), required: true)]
        case "trip":
            return [Field(name: "title", label: "Trip name", kind: .text(max: nil), required: true),
                    Field(name: "start", label: "First day", kind: .date(optional: false), required: true),
                    Field(name: "end", label: "Last day", kind: .date(optional: false), required: true),
                    Field(name: "summary", label: "Summary", kind: .textarea)]
        default: return []
        }
    }
}

struct RecordEditor: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let target: EditTarget
    @State private var draft: JSONObject = [:]
    @State private var error = ""
    @State private var loaded = false

    private var existing: Record? { target.recordId.flatMap { store.get($0) } }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(Forms.fields(target.kind, store)) { f in
                    FieldRow(field: f, draft: $draft, kind: target.kind)
                }
                if target.kind == "trip", Day.ok(draft.str("start")), draft.str("start") < Day.today {
                    Section { Label("The first day is in the past. That's fine if you're already on the trip.", systemImage: "info.circle").font(.footnote) }
                }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
                if let r = existing, r.kind != "trip" {
                    Section {
                        Button(role: .destructive) { dismiss(); app.removeWithUndo(r.id, what: Forms.titles[r.kind] ?? "item") } label: {
                            Text(r.kind == "spot" ? "Remove place" : "Delete")
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.fontWeight(.semibold) }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            draft = existing?.data ?? target.defaults
            if target.kind == "task", draft["group"] == nil { draft["group"] = "now" }
            if target.kind == "plan", draft["kind"] == nil { draft["kind"] = "note" }
            if target.kind == "spot", draft["cat"] == nil { draft["cat"] = "see" }
            if target.kind == "person", draft["diet"] == nil { draft["diet"] = "any" }
            if target.kind == "leg", draft["city"] == nil { draft["city"] = .string(store.cities.first?.id ?? "other") }
        }
    }

    private var title: String {
        if target.kind == "group" { return existing == nil ? "Pair people up" : "Edit pair" }
        return (existing == nil ? "Add " : "Edit ") + (Forms.titles[target.kind] ?? "item")
    }

    private func save() {
        var v = draft
        for f in Forms.fields(target.kind, store) where f.required {
            let val = v[f.name]
            if val == nil || val!.isNull || (val!.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false) {
                error = "\(f.label) is needed."; return
            }
        }
        switch target.kind {
        case "group":
            let m = v.list("members").filter { store.get($0)?.kind == "person" }
            if m.count < 2 { error = "Pick at least two people."; return }
            v["members"] = .list(m)
            if v.str("name").isEmpty { v["name"] = .string(Party.pairName(m.map { store.nameOf($0) })) }
            v["pair"] = .bool(m.count == 2)
        case "leg":
            if v.str("to") < v.str("from") { let a = v["from"]; v["from"] = v["to"]; v["to"] = a }
        case "trip":
            if v.str("end") < v.str("start") { error = "The last day is before the first day."; return }
        case "plan":
            let t = v.str("time"); if t.count == 4, t.dropFirst(1).hasPrefix(":") { v["time"] = .string("0" + t) }
        case "spot":
            if v["ll"]?.latLon == nil, let p = v["place"]?.object, let ll = p["ll"] { v["ll"] = ll }
            if v.str("hood").isEmpty, let h = store.nearestHood(v["ll"]?.latLon) { v["hood"] = .string(h.id) }
        case "city":
            if let p = v["place"]?.object {
                v["ll"] = p["ll"] ?? .null
                v["country"] = p["country"] ?? ""
                if let o = p["osm"] { v["osm"] = o }
                v["place"] = nil
            } else if existing == nil { error = "Pick the city from the search, so it has a place on the map."; return }
        default: break
        }
        if let r = existing { store.update(r.id, v) }
        else if let id = target.recordId, let raw = store.records[id] {
            store.put(id, kind: target.kind, data: raw.data.merging(v) { _, n in n })
            app.say("Someone else deleted this while you were editing. Your version is saved.")
        } else {
            var data = target.defaults.merging(v) { _, n in n }
            data["order"] = .number((Date().timeIntervalSince1970 * 1000).rounded())
            let id = target.kind == "trip" ? "trip" : TripStore.newId(target.kind)
            store.put(id, kind: target.kind, data: data)
            if target.kind == "hood" { app.showOnMap(hood: id) }
        }
        if target.kind == "trip" { Holidays.ensure(store) }
        dismiss()
    }
}

struct FieldRow: View {
    @Environment(TripStore.self) private var store
    let field: Field
    @Binding var draft: JSONObject
    let kind: String

    private func str(_ k: String) -> Binding<String> {
        Binding(get: { draft.str(k) }, set: { draft[k] = .string($0) })
    }

    var body: some View {
        switch field.kind {
        case .text(let max):
            Section {
                TextField(field.label, text: Binding(get: { draft.str(field.name) }, set: { nv in draft[field.name] = .string(max.map { m in String(nv.prefix(m)) } ?? nv) }))
            } header: { Text(field.label) } footer: { if !field.hint.isEmpty { Text(field.hint) } }
        case .textarea:
            Section {
                TextField(field.label, text: str(field.name), axis: .vertical).lineLimit(2...8)
            } header: { Text(field.label) } footer: { if !field.hint.isEmpty { Text(field.hint) } }
        case .select(let opts):
            Picker(field.label, selection: str(field.name)) {
                ForEach(opts, id: \.0) { o in Text(o.1).tag(o.0) }
            }
            .pickerStyle(.menu)
        case .who(let everyone):
            NavigationLink {
                WhoPicker(selection: Binding(get: { draft.list(field.name) }, set: { draft[field.name] = .list($0) }), everyone: everyone, title: field.label)
            } label: {
                LabeledContent(field.label, value: draft.list(field.name).isEmpty ? (everyone ? "Everyone" : "Nobody yet") : store.whoLabel(draft.list(field.name)))
            }
        case .date(let optional):
            DateField(label: field.label, iso: str(field.name), optional: optional, range: tripRange)
        case .time:
            TimeField(label: field.label, value: str(field.name))
        case .toggle:
            Toggle(field.label, isOn: Binding(get: { draft.flag(field.name) }, set: { draft[field.name] = .bool($0) }))
        case .link:
            Section(field.label) {
                TextField("Link text", text: Binding(get: { draft[field.name]?.array?.first?.string ?? "" }, set: { setLink(label: $0) }))
                TextField("https://…", text: Binding(get: { (draft[field.name]?.array ?? []).dropFirst().first?.string ?? "" }, set: { setLink(url: $0) }))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        case .location:
            LocationField(label: field.label, ll: Binding(get: { draft[field.name]?.latLon }, set: { draft[field.name] = $0?.json ?? .null }), hint: field.hint,
                          near: draft["ll"]?.latLon ?? store.hood(draft.str("hood"))?.ll ?? store.tripCenter)
        case .place(let cities):
            PlaceField(cities: cities, draft: $draft, kind: kind)
        case .tags:
            Section(field.label) {
                ForEach(TAGS, id: \.0) { t in
                    Toggle(t.1, isOn: Binding(get: { draft.list("tags").contains(t.0) }, set: { on in
                        var l = draft.list("tags").filter { $0 != t.0 }; if on { l.append(t.0) }; draft["tags"] = .list(l)
                    }))
                }
            }
        case .size:
            EmptyView()
        }
    }

    private var tripRange: ClosedRange<Date>? {
        guard let t = store.tripInfo, t.hasDates, let a = Day.date(t.start), let b = Day.date(t.end), a <= b else { return nil }
        return a...b
    }
    private func setLink(label: String? = nil, url: String? = nil) {
        let a = draft[field.name]?.array ?? []
        let l = label ?? a.first?.string ?? "", u = url ?? (a.count > 1 ? a[1].string ?? "" : "")
        draft[field.name] = l.isEmpty && u.isEmpty ? .null : .array([.string(l.isEmpty ? "Link" : l), .string(u)])
    }
}

struct DateField: View {
    var label: String
    @Binding var iso: String
    var optional: Bool
    var range: ClosedRange<Date>?
    var body: some View {
        if optional {
            Toggle(label, isOn: Binding(get: { Day.ok(iso) }, set: { iso = $0 ? Day.today : "" }))
        }
        if !optional || Day.ok(iso) {
            DatePicker(optional ? "Date" : label, selection: Binding(get: { Day.date(iso) ?? range?.lowerBound ?? Date() }, set: { iso = Day.iso($0) }), displayedComponents: .date)
                .onAppear { if !optional && !Day.ok(iso) { iso = Day.iso(range?.lowerBound ?? Date()) } }
        }
    }
}

struct TimeField: View {
    var label: String
    @Binding var value: String
    var body: some View {
        Toggle(label, isOn: Binding(get: { !value.isEmpty }, set: { value = $0 ? "09:00" : "" }))
        if !value.isEmpty {
            DatePicker("At", selection: Binding(get: {
                let k = Day.timeKey(value).split(separator: ":").compactMap { Int($0) }
                return Calendar.current.date(bySettingHour: k.count == 2 ? k[0] : 9, minute: k.count == 2 ? k[1] : 0, second: 0, of: Date()) ?? Date()
            }, set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                value = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
            }), displayedComponents: .hourAndMinute)
        }
    }
}

struct WhoPicker: View {
    @Environment(TripStore.self) private var store
    @Binding var selection: [String]
    var everyone: Bool
    var title: String
    var body: some View {
        List {
            if everyone {
                Button { selection = [] } label: { row("Everyone", "person.3", selection.isEmpty) }
            }
            if everyone, !store.groups.isEmpty {
                Section("Pairs") {
                    ForEach(store.groups) { g in Button { toggle(g.id) } label: { row(g.name, "person.2", selection.contains(g.id)) } }
                }
            }
            Section("People") {
                ForEach(store.people) { p in Button { toggle(p.id) } label: { row(p.name, "person", selection.contains(p.id)) } }
            }
        }
        .navigationTitle(title)
        .sensoryFeedback(.selection, trigger: selection)
    }
    private func toggle(_ id: String) { if let i = selection.firstIndex(of: id) { selection.remove(at: i) } else { selection.append(id) } }
    private func row(_ name: String, _ symbol: String, _ on: Bool) -> some View {
        HStack { Label(name, systemImage: symbol).foregroundStyle(Color.primary); Spacer(); if on { Image(systemName: "checkmark").foregroundStyle(.tint) } }
    }
}

/// A point on the map: shown in a small map, picked by moving the map under a pin.
struct LocationField: View {
    var label: String
    @Binding var ll: LatLon?
    var hint: String
    var near: LatLon?
    @State private var picking = false
    var body: some View {
        Section {
            if let ll {
                Map(initialPosition: .region(MKCoordinateRegion(center: ll.coordinate, latitudinalMeters: 800, longitudinalMeters: 800)), interactionModes: []) {
                    Marker(label, coordinate: ll.coordinate)
                }
                .frame(height: 140).listRowInsets(EdgeInsets())
                .id("\(ll.lat),\(ll.lon)")
            }
            Button(ll == nil ? "Pick on the map" : "Move the pin") { picking = true }
        } header: { Text(label) } footer: { if !hint.isEmpty { Text(hint) } }
        .sheet(isPresented: $picking) { PinPicker(start: ll ?? near) { ll = $0 } }
    }
}

struct PinPicker: View {
    var start: LatLon?
    var done: (LatLon) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var center: CLLocationCoordinate2D?
    @State private var position: MapCameraPosition = .automatic
    var body: some View {
        NavigationStack {
            Map(position: $position) { UserAnnotation() }
                .onMapCameraChange(frequency: .continuous) { center = $0.region.center }
                .overlay { Image(systemName: "mappin").font(.largeTitle).foregroundStyle(.red).offset(y: -16).allowsHitTesting(false) }
                .mapControls { MapUserLocationButton(); MapCompass() }
                .navigationTitle("Move the map to the spot").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Use this spot") { if let c = center { done(LatLon(coordinate: c)) }; dismiss() } }
                }
                .onAppear { if let s = start { position = .region(MKCoordinateRegion(center: s.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500)) } }
        }
    }
}
