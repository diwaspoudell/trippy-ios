import SwiftUI
import MapKit

/// On a trip day: a two-sentence brief of today, written on the iPhone from the saved plan.
struct TodayBriefSection: View {
    @Environment(TripStore.self) private var store
    let days: [String]
    @State private var brief = ""

    var body: some View {
        if OnDeviceAI.isAvailable, days.contains(Day.today) {
            Section {
                if brief.isEmpty { ProgressView().frame(maxWidth: .infinity) } else { Text(brief).font(.callout) }
            } header: { Label("Today", systemImage: "sun.max") }
            .task(id: "\(Day.today)|\(store.revision / 10)") { await load() }
        }
    }

    private func load() async {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            brief = (try? await OnDevicePlanner.dayBrief(Day.today, store: store)) ?? TripText.read(.day, date: Day.today)
        }
        #endif
    }
}

/// Type a plan in your own words; the on-device model fills the form, and Apple Maps finds the place.
struct QuickAddSection: View {
    @Environment(TripStore.self) private var store
    var edit: (EditTarget) -> Void
    @State private var text = ""
    @State private var busy = false
    @FocusState private var focused: Bool

    var body: some View {
        if OnDeviceAI.isAvailable, store.tripInfo?.hasDates == true {
            Section {
                HStack {
                    TextField("Dinner at Time Out Market on Friday at 8", text: $text, axis: .vertical)
                        .focused($focused).submitLabel(.done).onSubmit(run)
                    if busy { ProgressView() } else {
                        Button(action: run) { Image(systemName: "arrow.up.circle.fill").font(.title2) }.disabled(text.isEmpty)
                            .accessibilityLabel("Add to the plan")
                    }
                }
            } header: { Label("Add in your own words", systemImage: "apple.intelligence") } footer: {
                Text("Understood on this iPhone. You check the details before it's saved.")
            }
        }
    }

    private func run() {
        guard !text.isEmpty, !busy else { return }
        busy = true; focused = false
        Task {
            #if canImport(FoundationModels)
            if #available(iOS 26.0, *) {
                do {
                    var (data, item) = try await OnDevicePlanner.quickAdd(text, store: store)
                    if let item {
                        // Save the place too, so the plan item links to a real spot.
                        let place = AppleMaps.placeJSON(item)
                        let existing = store.spots.first { $0.place?.apple == place.str("apple") && !place.str("apple").isEmpty }
                        let id = existing?.id ?? TripStore.newId("spot")
                        if existing == nil {
                            store.put(id, kind: "spot", data: ["name": place["name"] ?? "Place", "note": "", "cat": .string(AppleMaps.category(item.pointOfInterestCategory).rawValue),
                                                               "hood": .string(store.nearestHood(place["ll"]?.latLon)?.id ?? ""), "tags": [], "who": data["who"] ?? [],
                                                               "ll": place["ll"] ?? .null, "place": .object(place), "order": .number((Date().timeIntervalSince1970 * 1000).rounded())])
                        }
                        data["spot"] = .string(id)
                    }
                    edit(.new("plan", data))
                    text = ""
                } catch {
                    edit(.new("plan", ["title": .string(text), "kind": "note"]))
                }
            }
            #endif
            busy = false
        }
    }
}
