import AppIntents
import Foundation

/// Siri, Shortcuts and Spotlight: ask what's next, jot down an idea, or jump to a tab.
struct WhatsNextIntent: AppIntent {
    static let title: LocalizedStringResource = "What's next on my trip"
    static let description = IntentDescription("Tells you what's planned next on the trip that's open in Trippy.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let s = AppModel.shared.store, let T = s.tripInfo else { return .result(dialog: "No trip is open in Trippy yet.") }
        let today = Day.today
        if T.hasDates, today < T.start {
            let n = Day.between(today, T.start)
            return .result(dialog: "\(T.title) starts in \(n) day\(n == 1 ? "" : "s"), on \(Day.fmt(T.start)).")
        }
        let next = s.planItems.filter { $0.date >= today && s.relevant($0.who) }
            .sorted { $0.date != $1.date ? $0.date < $1.date : Day.timeKey($0.time) < Day.timeKey($1.time) }
        guard let first = next.first else { return .result(dialog: "Nothing else is planned on \(T.title).") }
        let when = first.date == today ? "Today" : first.date == Day.add(today, 1) ? "Tomorrow" : Day.fmt(first.date)
        let place = s.spot(first.spot).map { " at \($0.name)" } ?? ""
        return .result(dialog: "\(when)\(first.time.isEmpty ? "" : " at \(first.time)"): \(first.title)\(place).")
    }
}

struct AddIdeaIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a trip idea"
    static let description = IntentDescription("Saves an idea to the trip's Ideas list, for everyone going.")

    @Parameter(title: "Idea", requestValueDialog: "What's the idea?")
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let s = AppModel.shared.store, s.hasTrip else { return .result(dialog: "No trip is open in Trippy yet.") }
        s.put(TripStore.newId("wish"), kind: "wish", data: ["text": .string(text), "who": .list(s.viewAs.isEmpty ? [] : [s.viewAs]), "order": .number((Date().timeIntervalSince1970 * 1000).rounded())])
        await s.sync().value
        return .result(dialog: "Added to \(s.tripInfo?.title ?? "the trip")'s ideas.")
    }
}

enum TripTabEntity: String, AppEnum {
    case plan, map, ask, book, people
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Trippy section"
    static let caseDisplayRepresentations: [TripTabEntity: DisplayRepresentation] = [
        .plan: "Plan", .map: "Map", .ask: "Ask the planner", .book: "Bookings", .people: "People",
    ]
}

struct OpenTabIntent: AppIntent {
    static let title: LocalizedStringResource = "Open a Trippy section"
    static let openAppWhenRun = true

    @Parameter(title: "Section", default: .plan)
    var tab: TripTabEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.tab = AppTab(rawValue: tab.rawValue) ?? .plan
        return .result()
    }
}

struct TrippyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WhatsNextIntent(), phrases: ["What's next in \(.applicationName)", "What's next on my \(.applicationName) trip"],
                    shortTitle: "What's next", systemImageName: "calendar")
        AppShortcut(intent: AddIdeaIntent(), phrases: ["Add a trip idea in \(.applicationName)", "Save an idea to \(.applicationName)"],
                    shortTitle: "Add an idea", systemImageName: "lightbulb")
        AppShortcut(intent: OpenTabIntent(), phrases: ["Open \(.applicationName) bookings", "Show my \(.applicationName) map"],
                    shortTitle: "Open Trippy", systemImageName: "map")
    }
}
