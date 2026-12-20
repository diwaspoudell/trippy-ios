import SwiftUI
import MapKit

struct AskView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Group {
                if let model = app.chat { chat(model) } else { Color.clear }
            }
            .tripChrome("Ask")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { sendPending() }
        .onChange(of: app.pendingQuestion) { _, _ in sendPending() }
    }

    private func sendPending() {
        guard let q = app.pendingQuestion, let model = app.chat else { return }
        app.pendingQuestion = nil
        model.send(q, store: store)
    }

    @ViewBuilder private func chat(_ m: AskModel) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if m.messages.isEmpty { intro(m) }
                    ForEach(Array(m.messages.enumerated()), id: \.element.id) { mi, msg in
                        MessageView(msg: msg, mi: mi, model: m).id(msg.id)
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: m.messages.count) { _, _ in withAnimation { proxy.scrollTo(m.messages.last?.id, anchor: .top) } }
        }
        .safeAreaInset(edge: .bottom) { inputBar(m) }
        .toolbar(content: {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if OnDeviceAI.isAvailable {
                        Toggle(isOn: Binding(get: { !m.preferOnline }, set: { m.preferOnline = !$0 })) { Label("Plan on this iPhone", systemImage: "iphone") }
                    }
                    if !m.messages.isEmpty { Button(role: .destructive) { m.clear() } label: { Label("Clear this chat", systemImage: "trash") } }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        })
    }

    private func intro(_ m: AskModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.tint)
            Text("Plan with AI").font(.title2.bold())
            Text(m.usesDevice
                 ? "Apple Intelligence answers on this iPhone and finds real places with Apple Maps. Nothing changes until someone taps Add."
                 : "Reads your live trip, finds real places, and suggests additions. Nothing changes until someone taps Add.")
                .foregroundStyle(.secondary)
            if !OnDeviceAI.isAvailable, let why = OnDeviceAI.unavailableReason { Label(why, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
            if !store.viewAs.isEmpty { Text("Planning for \(store.whoLabel([store.viewAs])).").font(.callout) }
            ForEach(suggestions(), id: \.1) { s in
                Button { m.send(s.1, store: store) } label: {
                    Label(s.1, systemImage: s.0).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
            }
        }
    }

    private func suggestions() -> [(String, String)] {
        let city = store.cities.first?.name, n = store.people.count
        var out: [(String, String)] = []
        if let loved = store.list("taste").first(where: { $0.data.num("v") == 1 })?.data.str("name"), !loved.isEmpty { out.append(("heart", "More places like \(loved)")) }
        out += [("fork.knife", "Dinner\(city.map { " in \($0)" } ?? "") that works for \(n > 1 ? "all \(n) of us" : "me")"),
                ("calendar", "Which days still need a plan, and what would fit them?"),
                ("leaf", "Vegetarian cafés\(city.map { " in \($0)" } ?? "")"),
                ("checklist", "What still needs booking?")]
        return Array(out.prefix(4))
    }

    private func inputBar(_ m: AskModel) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(m.usesDevice ? "Ask the planner…" : (store.status == .offline ? "You're offline. The planner needs a connection." : "Ask the planner…"), text: $input, axis: .vertical)
                .lineLimit(1...5).focused($focused)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18))
            Button {
                let q = input; input = ""
                m.send(q, store: store)
            } label: { Image(systemName: "arrow.up.circle.fill").font(.title).imageScale(.large) }
            .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel("Ask")
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }
}

struct MessageView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let msg: AskMessage
    let mi: Int
    let model: AskModel

    var body: some View {
        if msg.role == "user" {
            HStack { Spacer(minLength: 40); Text(Ids.hide(msg.text, store: store)).padding(12).background(.tint, in: RoundedRectangle(cornerRadius: 18)).foregroundStyle(.white) }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if msg.isJob { JobCard(job: msg).padding(12).background(.background.secondary, in: RoundedRectangle(cornerRadius: 14)) }
                if !msg.text.isEmpty { Text(rich(Ids.hide(msg.text, store: store))).foregroundStyle(msg.error ? Color.red : Color.primary) }
                let open = msg.proposals.indices.filter { isOpen(msg.proposals[$0]) }
                ForEach(Array(msg.proposals.enumerated()), id: \.offset) { pi, p in ProposalCard(p: p, mi: mi, pi: pi, model: model) }
                if open.count > 1 {
                    Button { addAll() } label: { Label("Add all \(open.count)", systemImage: "checkmark") }.buttonStyle(.borderedProminent).controlSize(.small)
                }
                if !msg.source.isEmpty && !msg.error && !msg.isActive {
                    Label(msg.source == "device" ? "Answered on this iPhone · places from Apple Maps" : "Answered by Trippy's online planner", systemImage: msg.source == "device" ? "iphone" : "cloud")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func isOpen(_ p: JSONObject) -> Bool { !p.flag("noped") && (p.str("added").isEmpty || store.get(p.str("added")) == nil) }

    private func addAll() {
        let order = ["city", "area", "stay", "spot", "plan", "task"]
        let list = msg.proposals.enumerated().filter { isOpen($0.element) }.sorted { (order.firstIndex(of: $0.element.str("type")) ?? 9) < (order.firstIndex(of: $1.element.str("type")) ?? 9) }
        for (pi, p) in list { model.setAdded(mi, pi, AskModel.accept(p, store: store)) }
        app.say("Added \(list.count) suggestions to the trip.")
    }

    /// The model's plain text with **bold** shown as bold.
    private func rich(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct ProposalCard: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    let p: JSONObject
    let mi: Int
    let pi: Int
    let model: AskModel

    var body: some View {
        let type = p.str("type")
        let added = p.str("added").isEmpty ? nil : store.get(p.str("added"))
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(kindLabel(type)).font(.caption2.weight(.bold)).textCase(.uppercase).foregroundStyle(.tint)
                Text(head(type)).font(.subheadline.weight(.semibold))
                Spacer()
            }
            let note = Ids.hide(p.str("note"), store: store)
            if type == "plan" { Text(Ids.hide(p.str("title"), store: store)).font(.subheadline) }
            if !p.str("where").isEmpty { Text(Ids.hide(p.str("where"), store: store)).font(.callout.weight(.medium)) }
            if !note.isEmpty { Text(note).font(.callout).foregroundStyle(.secondary) }
            if type == "walk", let w = p["walk"]?.object {
                let d = WalkData(json: w)
                Map(interactionModes: []) {
                    MapPolyline(coordinates: d.line.map(\.coordinate)).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    ForEach(Array(d.stops.enumerated()), id: \.offset) { i, st in
                        Annotation(st.name, coordinate: st.ll.coordinate) {
                            Text("\(i + 1)").font(.caption2.bold()).foregroundStyle(.white).frame(width: 20, height: 20).background(Circle().fill(Color.accentColor))
                        }
                    }
                }
                .frame(height: 170).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                ForEach(Array(d.stops.enumerated()), id: \.offset) { i, st in
                    Button { WalkData.open(st) } label: {
                        Text("\(i + 1). \(st.name)").font(.caption) + Text(st.desc.isEmpty ? "" : " · \(st.desc)").font(.caption).foregroundColor(.secondary)
                    }.buttonStyle(.plain)
                }
            }
            if let place = p["place"]?.object {
                let sub = [place.str("address"), place.str("kind").replacingOccurrences(of: "_", with: " ")].filter { !$0.isEmpty }.joined(separator: " · ")
                Label(place.str("name") + (sub.isEmpty ? "" : " · " + sub), systemImage: "mappin.and.ellipse").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if let ll = p["ll"]?.latLon ?? p["place"]?.object?.ll() {
                    Button { AppleMaps.pin(ll, name: p.str("name").isEmpty ? p["place"]?.object?.str("name") ?? "" : p.str("name")).openInMaps() } label: { Label("Apple Maps", systemImage: "map") }
                        .font(.caption).buttonStyle(.borderless)
                }
                Spacer()
                if p.flag("noped") { Label("Won't be suggested again", systemImage: "hand.thumbsdown").font(.caption).foregroundStyle(.secondary) }
                else if let added {
                    Button { open(added) } label: { Label("Added", systemImage: "checkmark") }.buttonStyle(.bordered).controlSize(.small)
                } else {
                    if let place = p["place"]?.object, (type == "spot" || type == "plan"), store.raters != nil {
                        Button { nope(place) } label: { Label("Not for me", systemImage: "hand.thumbsdown") }.buttonStyle(.bordered).controlSize(.small)
                    }
                    Button(type == "walk" ? "Save walk" : "Add") { model.setAdded(mi, pi, AskModel.accept(p, store: store)) }.buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .sensoryFeedback(.success, trigger: p.str("added"))
    }

    private func kindLabel(_ t: String) -> String { ["spot": "Place", "plan": "Plan", "task": "Task", "city": "City", "area": "Area", "stay": "Stay", "walk": "Walk"][t] ?? "Idea" }
    private func head(_ t: String) -> String {
        switch t {
        case "stay": return "\(store.cityName(p.str("city")).isEmpty ? "Elsewhere" : store.cityName(p.str("city"))) · \(Day.short(p.str("from"))) – \(Day.short(p.str("to")))"
        case "plan": return "\(Day.fmt(p.str("date")))\(p.str("time").isEmpty ? "" : " · " + p.str("time"))"
        case "task": return Ids.hide(p.str("title"), store: store) + (Day.ok(p.str("date")) ? " · by \(Day.short(p.str("date")))" : "")
        case "walk": return p.str("title") + (Day.ok(p.str("date")) ? " · \(Day.short(p.str("date")))" : "")
        default: return p.str("name")
        }
    }
    private func nope(_ place: JSONObject) {
        guard let x = store.tasteTarget(place: place, cat: p.str("cat"), hood: p.str("hood")), let ps = store.raters else { return }
        let v = store.rate(x, -1, people: ps)
        model.setNoped(mi, pi, v == -1)
    }
    private func open(_ r: Record) {
        switch r.kind {
        case "spot": app.showOnMap(hood: r.data.str("hood"), spot: r.id)
        case "hood": app.showOnMap(hood: r.id)
        case "task": app.tab = .book
        case "walk": app.showOnMap(walk: r.id)
        default: app.tab = .plan
        }
    }
}
