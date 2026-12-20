import Foundation
import SwiftUI
import Vision
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// One expense on the trip, shared like every other record (kind "expense").
/// split is who shares it (empty: everyone); paidBy is who paid.
struct Expense: Identifiable, Hashable {
    var id: String
    var title: String
    var amount: Double
    var currency: String
    var date: String
    var category: String
    var paidBy: String
    var split: [String]
    var note: String

    static let categories: [(String, String, String)] = [
        ("food", "Food and drink", "fork.knife"), ("stay", "Stay", "bed.double"), ("transport", "Transport", "tram"),
        ("sights", "Sights and tickets", "ticket"), ("shopping", "Shopping", "bag"), ("other", "Other", "creditcard"),
    ]
    var symbol: String { Expense.categories.first { $0.0 == category }?.2 ?? "creditcard" }
    var categoryLabel: String { Expense.categories.first { $0.0 == category }?.1 ?? "Other" }
}

extension TripStore {
    var expenses: [Expense] {
        list("expense").map { r in
            Expense(id: r.id, title: r.data.str("title"), amount: r.data.num("amount") ?? 0, currency: r.data.str("currency").isEmpty ? "EUR" : r.data.str("currency"),
                    date: r.data.str("date"), category: r.data.str("category").isEmpty ? "other" : r.data.str("category"),
                    paidBy: r.data.str("paidBy"), split: r.data.list("split"), note: r.data.str("note"))
        }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }
    /// A group trip: more than one person, so costs are shared.
    var isGroup: Bool { people.count > 1 }

    /// Each person's balance per currency: positive is owed to them, negative they owe.
    func balances() -> [String: [String: Double]] {
        var out: [String: [String: Double]] = [:]
        for e in expenses where e.amount > 0 {
            let who = e.split.isEmpty ? people.map(\.id) : e.split.filter { get($0) != nil }
            guard !who.isEmpty, !e.paidBy.isEmpty else { continue }
            out[e.currency, default: [:]][e.paidBy, default: 0] += e.amount
            for p in who { out[e.currency, default: [:]][p, default: 0] -= e.amount / Double(who.count) }
        }
        return out
    }

    /// The fewest payments that settle everyone, per currency.
    func settleUp() -> [(from: String, to: String, amount: Double, currency: String)] {
        var out: [(String, String, Double, String)] = []
        for (cur, b) in balances() {
            var owe = b.filter { $0.value < -0.005 }.map { ($0.key, -$0.value) }.sorted { $0.1 > $1.1 }
            var get = b.filter { $0.value > 0.005 }.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
            var i = 0, j = 0
            while i < owe.count && j < get.count {
                let x = min(owe[i].1, get[j].1)
                out.append((owe[i].0, get[j].0, (x * 100).rounded() / 100, cur))
                owe[i].1 -= x; get[j].1 -= x
                if owe[i].1 < 0.005 { i += 1 }
                if get[j].1 < 0.005 { j += 1 }
            }
        }
        return out.map { (from: $0.0, to: $0.1, amount: $0.2, currency: $0.3) }
    }
}

/// Reads a receipt on the iPhone: Vision finds the text, Apple's on-device model (or simple rules
/// when it isn't available) works out what it is, how much, which currency and which day.
enum ReceiptReader {
    struct Draft { var title = ""; var amount: Double?; var currency = ""; var date = ""; var category = "other" }

    static func read(_ image: UIImage, trip: TripInfo?) async -> Draft {
        let text = await recognise(image)
        if text.isEmpty { return Draft() }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), OnDeviceAI.isAvailable, let d = try? await model(text, trip: trip) { return d }
        #endif
        return rules(text)
    }

    static func recognise(_ image: UIImage) async -> String {
        guard let cg = image.cgImage else { return "" }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        return await Task.detached(priority: .userInitiated) {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: cg, orientation: orientation).perform([req])
            return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    @Generable struct Read {
        @Guide(description: "The shop, restaurant or company name, short")
        var merchant: String
        @Guide(description: "The amount actually paid (the final total, after tax and tip), as a number")
        var total: Double
        @Guide(description: "ISO 4217 currency code like EUR, USD, JPY, GBP")
        var currency: String
        @Guide(description: "The date on the receipt as YYYY-MM-DD, or empty")
        var date: String
        @Guide(description: "One of: food, stay, transport, sights, shopping, other")
        var category: String
    }
    @available(iOS 26.0, *)
    static func model(_ text: String, trip: TripInfo?) async throws -> Draft {
        let s = LanguageModelSession(instructions: "You read the text of a receipt and fill in what was paid. Use only what the receipt says.\(trip?.hasDates == true ? " The trip runs \(trip!.start) to \(trip!.end)." : "")")
        let r = try await s.respond(to: String(text.prefix(2500)), generating: Read.self).content
        return Draft(title: r.merchant, amount: r.total > 0 ? r.total : nil, currency: r.currency.uppercased().count == 3 ? r.currency.uppercased() : "",
                     date: Day.ok(r.date) ? r.date : "", category: Expense.categories.contains { $0.0 == r.category } ? r.category : "other")
    }
    #endif

    /// Without the model: the merchant is the first line, the total is the amount on a line that
    /// says total (else the largest), the currency from its symbol.
    static func rules(_ text: String) -> Draft {
        var d = Draft()
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        d.title = lines.first.map { String($0.prefix(40)) } ?? ""
        let num = try! NSRegularExpression(pattern: #"(\d{1,6}(?:[.,]\d{3})*[.,]\d{2})"#)
        func amounts(_ s: String) -> [Double] {
            num.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
                var t = String(s[Range(m.range, in: s)!])
                if t.dropLast(3).contains(",") || t.dropLast(3).contains(".") { t = t.replacingOccurrences(of: t.contains(",") && t.last(where: { $0 == "," || $0 == "." }) == "." ? "," : ".", with: "") }
                return Double(t.replacingOccurrences(of: ",", with: "."))
            }
        }
        let totalWords = ["total", "summe", "gesamt", "totale", "totaal", "importe", "montant", "合計", "betrag", "amount"]
        d.amount = lines.filter { l in totalWords.contains { l.lowercased().contains($0) } }.flatMap(amounts).max() ?? lines.flatMap(amounts).max()
        let symbols: [(String, String)] = [("€", "EUR"), ("EUR", "EUR"), ("£", "GBP"), ("GBP", "GBP"), ("$", "USD"), ("USD", "USD"), ("¥", "JPY"), ("円", "JPY"), ("CHF", "CHF")]
        d.currency = symbols.first { text.contains($0.0) }?.1 ?? ""
        let dateRe = try! NSRegularExpression(pattern: #"(\d{4})-(\d{2})-(\d{2})|(\d{1,2})[./](\d{1,2})[./](\d{2,4})"#)
        if let m = dateRe.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            func g(_ i: Int) -> String? { Range(m.range(at: i), in: text).map { String(text[$0]) } }
            if let y = g(1), let mo = g(2), let da = g(3) { d.date = "\(y)-\(mo)-\(da)" }
            else if let da = g(4), let mo = g(5), var y = g(6) {
                if y.count == 2 { y = "20" + y }
                d.date = String(format: "%@-%02d-%02d", y, Int(mo) ?? 1, Int(da) ?? 1)
            }
            if !Day.ok(d.date) { d.date = "" }
        }
        return d
    }
}

extension CGImagePropertyOrientation {
    init(_ o: UIImage.Orientation) {
        switch o {
        case .up: self = .up; case .down: self = .down; case .left: self = .left; case .right: self = .right
        case .upMirrored: self = .upMirrored; case .downMirrored: self = .downMirrored; case .leftMirrored: self = .leftMirrored; case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
