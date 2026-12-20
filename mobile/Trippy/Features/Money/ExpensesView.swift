import SwiftUI
import PhotosUI
import VisionKit

/// Money on the trip: add a receipt and the iPhone reads it; on a group trip Trippy asks once how
/// to split it and keeps who owes whom; on a personal trip it just keeps the totals.
struct ExpensesView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var photo: PhotosPickerItem?
    @State private var reading = false
    @State private var draft: ExpenseDraft?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if VNDocumentCameraViewController.isSupported {
                        Button { scanning = true } label: { Label("Scan a receipt", systemImage: "doc.viewfinder") }
                    }
                    PhotosPicker(selection: $photo, matching: .images) { Label("Choose a receipt photo", systemImage: "photo") }
                    Button { draft = ExpenseDraft(store: store) } label: { Label("Add without a receipt", systemImage: "square.and.pencil") }
                    if reading { HStack { ProgressView(); Text("Reading the receipt on this iPhone").foregroundStyle(.secondary) } }
                }
                totals
                if store.isGroup { balances }
                let all = store.expenses
                ForEach(Array(Dictionary(grouping: all, by: \.date).sorted { $0.key > $1.key }), id: \.key) { day, items in
                    Section(Day.ok(day) ? Day.fmt(day, .dateTime.weekday(.wide).month().day()) : "No date") {
                        ForEach(items) { e in
                            Button { draft = ExpenseDraft(store: store, editing: e) } label: { row(e) }.buttonStyle(.plain)
                                .swipeActions { Button("Delete", role: .destructive) { app.removeWithUndo(e.id, what: "expense") } }
                        }
                    }
                }
            }
            .navigationTitle("Money")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $scanning) {
                ReceiptCamera { img in scanning = false; if let img { read(img) } }.ignoresSafeArea()
            }
            .sheet(item: $draft) { ExpenseEditor(draft: $0) }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) { read(img) }
                    photo = nil
                }
            }
        }
    }

    private func read(_ img: UIImage) {
        reading = true
        Task {
            let d = await ReceiptReader.read(img, trip: store.tripInfo)
            reading = false
            draft = ExpenseDraft(store: store, from: d)
        }
    }

    @ViewBuilder private var totals: some View {
        let all = store.expenses
        let byCur = Dictionary(grouping: all, by: \.currency).mapValues { $0.reduce(0) { $0 + $1.amount } }
        if !byCur.isEmpty {
            Section("Spent") {
                ForEach(byCur.sorted { $0.value > $1.value }, id: \.key) { cur, total in
                    LabeledContent(cur, value: total.formatted(.currency(code: cur)))
                }
                let byCat = Dictionary(grouping: all, by: \.category)
                ForEach(Expense.categories.filter { byCat[$0.0] != nil }, id: \.0) { c in
                    let sums = Dictionary(grouping: byCat[c.0]!, by: \.currency).map { $0.value.reduce(0) { $0 + $1.amount }.formatted(.currency(code: $0.key)) }
                    LabeledContent { Text(sums.joined(separator: ", ")) } label: { Label(c.1, systemImage: c.2) }
                        .font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder private var balances: some View {
        let moves = store.settleUp()
        Section {
            if moves.isEmpty { Text(store.expenses.isEmpty ? "Add what someone paid, and Trippy keeps track of who owes whom." : "Everyone's even.").foregroundStyle(.secondary) }
            ForEach(Array(moves.enumerated()), id: \.offset) { _, m in
                LabeledContent("\(store.nameOf(m.from)) owes \(store.nameOf(m.to))", value: m.amount.formatted(.currency(code: m.currency)))
            }
        } header: { Text("Who owes whom") } footer: {
            if !moves.isEmpty { Text("The fewest payments that settle everyone, kept in each currency.") }
        }
    }

    private func row(_ e: Expense) -> some View {
        HStack(spacing: 12) {
            Image(systemName: e.symbol).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title.isEmpty ? e.categoryLabel : e.title).lineLimit(1)
                if store.isGroup {
                    Text("\(store.nameOf(e.paidBy)) paid · \(e.split.isEmpty ? "split by everyone" : "split by \(e.split.map { store.nameOf($0) }.joined(separator: ", "))")")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Text(e.amount.formatted(.currency(code: e.currency))).monospacedDigit()
        }
        .contentShape(Rectangle())
    }
}

/// What the editor works on: read from a receipt, or typed, or an expense being changed.
struct ExpenseDraft: Identifiable {
    var id = UUID()
    var editing: String?
    var title = "", amount: Double?, currency = "", date = Day.today, category = "other", paidBy = "", split: Set<String> = [], note = ""
    var fromReceipt = false

    @MainActor init(store s: TripStore, editing e: Expense? = nil, from d: ReceiptReader.Draft? = nil) {
        currency = s.expenses.first?.currency ?? (Locale.current.currency?.identifier ?? "EUR")
        paidBy = s.viewAs.isEmpty ? (s.people.first?.id ?? "") : (s.resolve([s.viewAs]).first ?? "")
        if let e {
            editing = e.id; title = e.title; amount = e.amount; currency = e.currency; date = e.date; category = e.category; paidBy = e.paidBy; split = Set(e.split); note = e.note
        }
        if let d {
            fromReceipt = true; title = d.title; amount = d.amount; category = d.category
            if !d.currency.isEmpty { currency = d.currency }
            if Day.ok(d.date) { date = d.date }
        }
    }
}

struct ExpenseEditor: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: ExpenseDraft
    @State private var splitMode = 0   // 0 everyone, 1 just the payer, 2 choose

    var body: some View {
        NavigationStack {
            Form {
                if draft.fromReceipt {
                    Section { Label("Read from the receipt on this iPhone. Check the total before saving.", systemImage: "text.viewfinder").font(.subheadline).foregroundStyle(.secondary) }
                }
                Section {
                    TextField("What was it", text: $draft.title)
                    HStack {
                        TextField("Amount", value: $draft.amount, format: .number.precision(.fractionLength(0...2))).keyboardType(.decimalPad)
                        TextField("Currency", text: $draft.currency).textInputAutocapitalization(.characters).frame(width: 70).multilineTextAlignment(.trailing)
                    }
                    Picker("Category", selection: $draft.category) { ForEach(Expense.categories, id: \.0) { Label($0.1, systemImage: $0.2).tag($0.0) } }
                    DateField(label: "Day", iso: $draft.date, optional: false, range: nil)
                }
                if store.isGroup {
                    Section {
                        Picker("Paid by", selection: $draft.paidBy) { ForEach(store.people) { Text($0.name).tag($0.id) } }
                        Picker("Split", selection: $splitMode) {
                            Text("Everyone").tag(0); Text("Just \(store.nameOf(draft.paidBy))").tag(1); Text("Choose").tag(2)
                        }
                        if splitMode == 2 {
                            ForEach(store.people) { p in
                                Toggle(p.name, isOn: Binding(get: { draft.split.contains(p.id) }, set: { if $0 { draft.split.insert(p.id) } else { draft.split.remove(p.id) } }))
                            }
                            ForEach(store.groups.filter(\.pair)) { g in
                                Button("Just \(g.name)") { draft.split = Set(g.members) }
                            }
                        }
                    } header: { Text("How to split it") }
                }
                Section { TextField("Note", text: $draft.note, axis: .vertical) }
            }
            .navigationTitle(draft.editing == nil ? "New expense" : "Expense").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled((draft.amount ?? 0) <= 0 || draft.currency.count != 3) }
            }
            .onAppear { splitMode = draft.split.isEmpty ? 0 : (draft.split == [draft.paidBy] ? 1 : 2) }
        }
    }

    private func save() {
        let split: [String] = splitMode == 0 ? [] : splitMode == 1 ? [draft.paidBy] : Array(draft.split)
        let data: JSONObject = ["title": .string(draft.title), "amount": .number(draft.amount ?? 0), "currency": .string(draft.currency.uppercased()),
                                "date": .string(draft.date), "category": .string(draft.category), "paidBy": .string(draft.paidBy), "split": .list(split), "note": .string(draft.note),
                                "order": .number((Date().timeIntervalSince1970 * 1000).rounded())]
        if let id = draft.editing { store.update(id, data) } else { store.put(TripStore.newId("expense"), kind: "expense", data: data) }
        dismiss()
    }
}

/// VisionKit's document camera: finds the receipt's edges and flattens it.
struct ReceiptCamera: UIViewControllerRepresentable {
    var done: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController(); vc.delegate = context.coordinator; return vc
    }
    func updateUIViewController(_ vc: VNDocumentCameraViewController, context: Context) {}
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: (UIImage?) -> Void
        init(done: @escaping (UIImage?) -> Void) { self.done = done }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) { done(scan.pageCount > 0 ? scan.imageOfPage(at: 0) : nil) }
        func documentCameraViewControllerDidCancel(_ c: VNDocumentCameraViewController) { done(nil) }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFailWithError error: Error) { done(nil) }
    }
}
