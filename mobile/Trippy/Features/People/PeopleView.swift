import SwiftUI
#if canImport(Translation)
import Translation
#endif

struct PeopleView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @State private var editing: EditTarget?
    @State private var card: Record?

    var body: some View {
        NavigationStack {
            let P = store.people, G = store.groups
            List {
                Section {
                    ForEach(P) { p in
                        Button { if let r = store.get(p.id) { editing = .edit(r) } } label: {
                            HStack(spacing: 12) {
                                Avatar(name: p.name, seed: G.first { $0.members.contains(p.id) }?.id ?? p.id, size: 36)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.name).font(.headline).foregroundStyle(Color.primary)
                                    HStack {
                                        Tag(text: dietLabel(p.diet), color: p.diet == "any" ? .secondary : .green, symbol: p.diet == "any" ? "fork.knife" : "leaf")
                                        ForEach(G.filter { $0.members.contains(p.id) }) { g in Tag(text: g.name, color: .blue) }
                                    }
                                    if !p.note.isEmpty { Text(p.note).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                        .swipeActions { Button("Delete", role: .destructive) { app.removeWithUndo(p.id, what: "traveller") } }
                    }
                } header: { SectionHeader(title: "Travellers") { editing = .new("person", ["diet": "any"]) } } footer: { Text("\(P.count) \(P.count == 1 ? "person" : "people") · plans can be for everyone\(G.isEmpty ? "" : ", a pair") or one person") }

                if P.count > 1 || !G.isEmpty {
                    Section {
                        ForEach(G) { g in
                            Button { if let r = store.get(g.id) { editing = .edit(r) } } label: {
                                HStack {
                                    HStack(spacing: -8) { ForEach(g.members.prefix(3), id: \.self) { m in Avatar(name: store.nameOf(m), seed: g.id, size: 28) } }
                                    Text(g.name).foregroundStyle(Color.primary)
                                    Spacer()
                                    Text(g.members.count > 2 ? "Group" : "Pair").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions { Button("Delete", role: .destructive) { app.removeWithUndo(g.id, what: "pair") } }
                        }
                    } header: { SectionHeader(title: G.contains { $0.members.count > 2 } ? "Pairs and groups" : "Pairs") { editing = .new("group", ["members": [], "pair": true]) } } footer: { Text("Optional. For a couple, or two people who share a room or split costs.") }
                }

                Section {
                    ForEach(store.list("diet")) { r in
                        let forWho = r.data.str("diet").isEmpty ? [] : P.filter { $0.diet == r.data.str("diet") }.map(\.name)
                        Button { card = r } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(r.data.str("title") + (forWho.isEmpty ? "" : " · " + forWho.joined(separator: ", "))).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text(DietText.shown(r, store: store)).font(.title3).foregroundStyle(Color.primary)
                                if !r.data.str("en").isEmpty { Text(r.data.str("en")).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .autoTranslate(r)
                        .swipeActions {
                            Button("Delete", role: .destructive) { app.removeWithUndo(r.id, what: "diet card") }
                            Button("Edit") { editing = .edit(r) }
                        }
                    }
                } header: { SectionHeader(title: "Diet cards") { editing = .new("diet") } } footer: { Text("Show these to staff when ordering. Tap a card for full screen. This iPhone translates them with Apple's Translation into the language where you are, offline once the language is downloaded. Machine translation can be wrong; ask a native speaker to check before you rely on it.") }
            }
            .listStyle(.insetGrouped)
            .tripChrome("People")
            .sheet(item: $editing) { RecordEditor(target: $0) }
            .fullScreenCover(item: $card) { r in DietCardFullScreen(record: r) }
        }
    }
}

/// A diet card big enough to hold up to staff: full screen, bright, with an on-device translation.
struct DietCardFullScreen: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let record: Record
    @State private var brightness: CGFloat = 0.5

    var body: some View {
        let r = store.get(record.id) ?? record
        VStack(spacing: 24) {
            Spacer()
            Text(DietText.shown(r, store: store)).font(.system(.largeTitle, weight: .semibold)).multilineTextAlignment(.center).minimumScaleFactor(0.4)
            if !r.data.str("en").isEmpty { Text(r.data.str("en")).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if let lang = DietText.language(store) {
                Text(Locale.current.localizedString(forLanguageCode: lang.languageCode?.identifier ?? "") ?? "").font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            Text("Tap anywhere to close").font(.footnote).foregroundStyle(.tertiary)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
        .autoTranslate(r)
        .onAppear { brightness = UIScreen.main.brightness; UIScreen.main.brightness = 1 }
        .onDisappear { UIScreen.main.brightness = brightness }
        .statusBarHidden()
    }

}

/// What a diet card shows: its translation into the language where the trip is now, made on
/// this iPhone by Apple's Translation and kept on the card (tr[language]) for everyone.
@MainActor
enum DietText {
    /// The language of the country the trip is in now (the current or next stay's city), else its first country.
    static func language(_ s: TripStore) -> Locale.Language? {
        let today = Day.today
        let leg = s.legs.sorted { $0.from < $1.from }.first { $0.to >= today }
        let cc = (leg.flatMap { s.cityOf($0.city)?.country } ?? s.cities.first?.country).flatMap { $0.isEmpty ? nil : $0 } ?? s.tripCountries.first
        guard let cc = cc?.uppercased() else { return nil }
        // Apple's likely-language data: the language whose most likely region is this country.
        let ids = Locale.availableIdentifiers.filter { $0.hasSuffix("_" + cc) }.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        let langs = Array(NSOrderedSet(array: ids)).compactMap { $0 as? String }
        let best = langs.first { Locale.Language(identifier: $0).maximalIdentifier.hasSuffix("-" + cc) && $0 != "en" } ?? langs.first { $0 != "en" }
        guard let best else { return nil }
        return Locale.Language(identifier: best)
    }
    static func shown(_ r: Record, store s: TripStore) -> String {
        if let l = language(s)?.languageCode?.identifier {
            if let t = r.data["tr"]?[l]?.string, !t.isEmpty { return t }
            if l == "ja", !r.data.str("ja").isEmpty { return r.data.str("ja") }
        }
        return r.data.str("ja").isEmpty ? r.data.str("en") : r.data.str("ja")
    }
    static func needs(_ r: Record, store s: TripStore) -> Locale.Language? {
        guard !r.data.str("en").isEmpty, let lang = language(s), let l = lang.languageCode?.identifier else { return nil }
        if let t = r.data["tr"]?[l]?.string, !t.isEmpty { return nil }
        return lang
    }
}

extension View {
    /// Translates a diet card's English as soon as it shows, on this iPhone. When the language
    /// isn't downloaded yet, iOS asks once to download it.
    @ViewBuilder func autoTranslate(_ r: Record) -> some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) { modifier(AutoTranslate(record: r)) } else { self }
        #else
        self
        #endif
    }
}

#if canImport(Translation)
@available(iOS 18.0, *)
private struct AutoTranslate: ViewModifier {
    @Environment(TripStore.self) private var store
    let record: Record
    @State private var config: TranslationSession.Configuration?
    func body(content: Content) -> some View {
        content
            .translationTask(config) { session in
                let r = store.get(record.id) ?? record
                guard let target = config?.target, let l = target.languageCode?.identifier,
                      let out = try? await session.translate(r.data.str("en")).targetText else { return }
                await MainActor.run {
                    var tr = (store.get(record.id) ?? record).data["tr"]?.object ?? [:]
                    tr[l] = .string(out)
                    store.update(record.id, ["tr": .object(tr)])
                }
            }
            .task(id: record.data.str("en")) {
                if let lang = DietText.needs(store.get(record.id) ?? record, store: store) {
                    config = TranslationSession.Configuration(source: Locale.Language(identifier: "en"), target: lang)
                }
            }
    }
}
#endif
