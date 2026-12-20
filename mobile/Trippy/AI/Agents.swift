import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What Trippy has learned about this person's taste, across all their trips on this phone:
/// counts of what they kept and removed, and why. Specialists and the trip manager read it as a
/// few short lines; the rule-based ranking reads the counts.
@MainActor
enum TasteNotes {
    private static let key = "taste-notes-v1"
    /// "shelf|what|detail" → count. what is keep, or a removal reason.
    static var counts: [String: Int] {
        get { (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func kept(_ p: Pick) { counts["\(p.shelf.rawValue)|keep|\(p.kind.lowercased())", default: 0] += 1 }
    static func removed(_ p: Pick, _ why: RemoveReason?) {
        guard let why else { return }
        counts["\(p.shelf.rawValue)|\(why.rawValue)|\(why == .style ? p.kind.lowercased() : "")", default: 0] += 1
    }
    static func count(_ shelf: Shelf, _ what: String, _ detail: String = "") -> Int { counts["\(shelf.rawValue)|\(what)|\(detail)"] ?? 0 }

    /// At most six plain lines for one shelf, strongest first.
    static func lines(_ shelf: Shelf) -> [String] {
        var out: [(Int, String)] = []
        for (k, n) in counts where n > 0 {
            let p = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 3, p[0] == shelf.rawValue else { continue }
            switch p[1] {
            case "keep": out.append((n, "Often keeps: \(p[2]) (\(n))"))
            case "pricey": out.append((n, "Removed places as too pricey \(n) time\(n == 1 ? "" : "s")"))
            case "style": out.append((n, "Not their kind of place: \(p[2]) (\(n))"))
            case "far": out.append((n, "Removed places as too far \(n) time\(n == 1 ? "" : "s")"))
            case "touristy": out.append((n, "Finds the busiest sights too touristy (\(n))"))
            case "diet": out.append((n, "Removed food places that didn't fit their diet (\(n))"))
            default: break
            }
        }
        return out.sorted { $0.0 > $1.0 }.prefix(6).map(\.1)
    }
}

/// The trip as a few facts every agent gets.
@MainActor
struct TripBrief {
    var place: String, dates: String, budget: String, diets: String, travellers: Int
    init(_ s: TripStore, place: String) {
        self.place = place
        let T = s.tripInfo
        dates = T?.hasDates == true ? "\(T!.start) to \(T!.end)" : "dates not set"
        budget = T?.budget ?? "mid"
        let d = s.partyDiets([]).filter { $0 != "any" }
        diets = d.isEmpty ? "no diet needs" : d.sorted().joined(separator: ", ")
        travellers = max(1, s.people.count)
    }
    var text: String { "Trip: \(place), \(dates), \(travellers) traveller\(travellers == 1 ? "" : "s"), budget \(budget), \(diets)." }
}

#if canImport(FoundationModels)

/// An agent team on Apple's on-device model. Each specialist has its own short brief, sees only
/// its own shelf's candidates (found with Apple Maps), and writes why each pick suits this
/// traveller. The trip manager checks the picks against the trip and what the traveller has
/// removed before, and sends weak ones back once. The model's context is small, so each agent
/// gets a fresh session with only what its job needs.
@available(iOS 26.0, *)
@MainActor
enum AgentTeam {
    @Generable struct Choice {
        @Guide(description: "The candidate id, like c3")
        var id: String
        @Guide(description: "One short sentence on why it suits this traveller, from the facts given only")
        var why: String
    }
    @Generable struct Picks {
        @Guide(description: "The best candidates for this traveller, best first, at most 8")
        var picks: [Choice]
    }
    @Generable struct Verdict {
        @Guide(description: "Picks that should not be shown, with the reason")
        var reject: [Rejection]
    }
    @Generable struct Rejection {
        var id: String
        @Guide(description: "A short reason, like 'a museum, which they remove' or 'not vegetarian'")
        var reason: String
    }

    static let roles: [Shelf: String] = [
        .stay: "You are Trippy's stays expert. You pick hotels and guesthouses that put the traveller within an easy walk of what they came to see, at their budget.",
        .see: "You are Trippy's sights expert. You pick what is genuinely worth seeing for this traveller, mixing the famous with the characterful, and skip what they've shown they don't like.",
        .eat: "You are Trippy's food expert. You pick places to eat that fit everyone's diet and budget, near where they'll be, with local character.",
    ]
    static let managerRole = "You are Trippy's trip manager. You review an expert's picks before the traveller sees them. Reject a pick only if it clearly breaks the trip's facts or the traveller's past removals. Keep everything else."

    /// Picks from these candidates for one shelf. Returns nil when the model can't help, and the
    /// rule-based order stands.
    static func curate(_ shelf: Shelf, candidates: [Pick], brief: TripBrief, report: (String) -> Void) async -> [Pick]? {
        guard OnDeviceAI.isAvailable, candidates.count > 2 else { return nil }
        let list = Array(candidates.prefix(15))
        let ids = Dictionary(uniqueKeysWithValues: list.enumerated().map { ("c\($0.offset + 1)", $0.element) })
        let notes = TasteNotes.lines(shelf)
        let facts = brief.text + (notes.isEmpty ? "" : "\nWhat this traveller has shown before:\n- " + notes.joined(separator: "\n- "))
        func menu(_ skip: Set<String>) -> String {
            ids.sorted { Int($0.key.dropFirst())! < Int($1.key.dropFirst())! }.filter { !skip.contains($0.key) }
                .map { "\($0.key): \($0.value.name) (\($0.value.kind)\($0.value.area.isEmpty ? "" : ", \($0.value.area)"), \($0.value.why))" }.joined(separator: "\n")
        }
        do {
            report("\(shelf.short) expert is choosing")
            let expert = LanguageModelSession(instructions: (roles[shelf] ?? "") + " Only choose from the candidates given. Never invent facts like prices or opening hours.")
            var chosen = try await expert.respond(to: "\(facts)\n\nCandidates from Apple Maps:\n\(menu([]))", generating: Picks.self).content.picks.filter { ids[$0.id.lowercased()] != nil }
            report("Trip manager is checking")
            let manager = LanguageModelSession(instructions: managerRole)
            let shown = chosen.map { "\($0.id): \(ids[$0.id.lowercased()]!.name) (\(ids[$0.id.lowercased()]!.kind)): \($0.why)" }.joined(separator: "\n")
            let verdict = try await manager.respond(to: "\(facts)\n\nThe \(shelf.short.lowercased()) expert's picks:\n\(shown)", generating: Verdict.self).content
            let rejected = Set(verdict.reject.map { $0.id.lowercased() })
            if !rejected.isEmpty {
                // Back to the expert once, with the manager's reasons, for replacements.
                report("\(shelf.short) expert is replacing \(rejected.count)")
                let why = verdict.reject.map { "\($0.id): \($0.reason)" }.joined(separator: "\n")
                chosen.removeAll { rejected.contains($0.id.lowercased()) }
                let skip = rejected.union(chosen.map { $0.id.lowercased() })
                let more = try await expert.respond(to: "The trip manager rejected these:\n\(why)\nChoose up to \(rejected.count) replacements from the candidates left:\n\(menu(skip))", generating: Picks.self).content.picks
                chosen += more.filter { ids[$0.id.lowercased()] != nil && !skip.contains($0.id.lowercased()) }.prefix(rejected.count)
            }
            let out = chosen.compactMap { c -> Pick? in
                guard var p = ids[c.id.lowercased()] else { return nil }
                let w = c.why.trimmingCharacters(in: .whitespacesAndNewlines)
                if !w.isEmpty { p.why = String(w.prefix(90)) }
                return p
            }
            return out.isEmpty ? nil : out
        } catch {
            return nil
        }
    }
}
#endif
