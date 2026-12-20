import SwiftUI

struct BookView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @State private var editing: EditTarget?
    @State private var filter = "all"
    @State private var everyone = false
    @State private var reminders = Set<String>()
    @State private var link: URL?

    var body: some View {
        NavigationStack {
            let all = store.tasks
            let tasks = everyone ? all : all.filter { store.relevant($0.owner) }
            let done = tasks.filter { store.isDone(task: $0.id) }.count
            List {
                Section {
                    HStack(spacing: 16) {
                        Gauge(value: Double(done), in: 0...Double(max(1, tasks.count))) { EmptyView() } currentValueLabel: {
                            Text("\(tasks.isEmpty ? 0 : Int((Double(done) / Double(tasks.count) * 100).rounded()))%").font(.caption.bold())
                        }
                        .gaugeStyle(.accessoryCircularCapacity).tint(.green)
                        VStack(alignment: .leading) {
                            Text("\(done) of \(tasks.count) done").font(.headline)
                            Text(store.viewAs.isEmpty ? "Bookings and decisions for everyone" : "\(store.whoLabel([store.viewAs]))'s and shared tasks").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Picker("Show", selection: $filter) {
                        Text("All").tag("all"); Text("To do").tag("todo"); Text("Must-do").tag("must"); Text("Done").tag("done")
                    }.pickerStyle(.segmented)
                    AskAIButton(question: "Which of our open booking tasks should we do first, and is anything missing that usually needs booking ahead for our dates and plans?", label: "What should we book next?")
                }
                ForEach(TASK_GROUPS, id: \.0) { g in
                    let inGroup = tasks.filter { $0.group == g.0 }
                    let list = inGroup.filter(keep).sorted { g.0 == "release" ? ($0.date.isEmpty ? "9999" : $0.date) < ($1.date.isEmpty ? "9999" : $1.date) : false }
                    if !(inGroup.isEmpty && g.0 != "now") && !(list.isEmpty && filter != "all") {
                        Section {
                            if list.isEmpty { Text("Nothing here.").foregroundStyle(.secondary) }
                            ForEach(list) { t in row(t) }
                        } header: {
                            SectionHeader(title: "\(g.1) · \(inGroup.filter { !store.isDone(task: $0.id) }.count) open") {
                                editing = .new("task", ["group": .string(g.0), "owner": store.viewAs.isEmpty ? [] : .list([store.viewAs])])
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .tripChrome("Book")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { addToCalendar(tasks) } label: { Label("Add booking days to Calendar", systemImage: "calendar.badge.plus") }
                        if !store.viewAs.isEmpty { Toggle(isOn: $everyone) { Label("Show everyone's", systemImage: "person.3") } }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .sheet(item: $editing) { RecordEditor(target: $0) }
            .sheet(item: Binding(get: { link.map { IdentifiedString(value: $0.absoluteString) } }, set: { link = $0.flatMap { URL(string: $0.value) } })) { l in
                SafariView(url: URL(string: l.value)!).ignoresSafeArea()
            }
            .task { reminders = await Notifications.pending() }
            .refreshable { await store.sync().value }
        }
    }

    private func keep(_ t: TaskItem) -> Bool {
        let on = store.isDone(task: t.id)
        switch filter { case "todo": return !on; case "must": return !t.optional && !on; case "done": return on; default: return true }
    }

    private func row(_ t: TaskItem) -> some View {
        let on = store.isDone(task: t.id)
        let n = Day.ok(t.date) ? Day.between(Day.today, t.date) : nil
        return HStack(alignment: .top, spacing: 10) {
            Button { toggle(t) } label: { Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Color.green : Color.secondary) }
                .buttonStyle(.plain).accessibilityLabel(on ? "Mark not done" : "Mark done")
            Button { if let r = store.get(t.id) { editing = .edit(r) } } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.title).foregroundStyle(Color.primary).strikethrough(on)
                    if !t.detail.isEmpty { Text(t.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                    FlowRow {
                        if let n {
                            Tag(text: Day.short(t.date) + (on ? "" : n > 0 ? " · in \(n) day\(n == 1 ? "" : "s")" : n == 0 ? " · today" : " · open now"),
                                color: !on && n <= 7 ? .orange : .secondary, symbol: "calendar")
                        }
                        if reminders.contains("task-\(t.id)") { Tag(text: "Reminder set", color: .blue, symbol: "bell.fill") }
                        if t.optional { Tag(text: "Optional") }
                        AITag(by: t.by); WhoChip(who: t.owner)
                    }
                    if let u = safeURL(t.linkURL) {
                        Button { link = u } label: { Label(t.linkLabel.isEmpty ? "Open link" : t.linkLabel, systemImage: "safari").font(.caption) }.buttonStyle(.borderless)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain)
        }
        .swipeActions(edge: .leading) { Button(on ? "Not done" : "Done") { toggle(t) }.tint(.green) }
        .swipeActions(edge: .trailing) { Button("Delete", role: .destructive) { app.removeWithUndo(t.id, what: "task") } }
        .contextMenu {
            if Day.ok(t.date), (n ?? -1) >= 0 {
                if reminders.contains("task-\(t.id)") {
                    Button { Notifications.cancel(t.id); reminders.remove("task-\(t.id)") } label: { Label("Cancel the reminder", systemImage: "bell.slash") }
                } else {
                    Button { remind(t) } label: { Label("Remind me when it opens", systemImage: "bell") }
                }
            }
            Button { if let r = store.get(t.id) { editing = .edit(r) } } label: { Label("Edit", systemImage: "pencil") }
            Button(role: .destructive) { app.removeWithUndo(t.id, what: "task") } label: { Label("Delete", systemImage: "trash") }
        }
        .sensoryFeedback(.success, trigger: on)
    }

    private func toggle(_ t: TaskItem) {
        let on = !store.isDone(task: t.id)
        store.setFlag("taskdone:" + t.id, kind: "taskdone", on)
        if on { Notifications.cancel(t.id) }
        if ["todo", "must", "done"].contains(filter) {
            app.say(on ? "Marked done" : "Marked not done") { store.setFlag("taskdone:" + t.id, kind: "taskdone", !on) }
        }
    }

    private func remind(_ t: TaskItem) {
        Task {
            let msg = await Notifications.remind(t, tripTitle: store.tripInfo?.title ?? "Trippy")
            reminders = await Notifications.pending()
            app.say(msg)
        }
    }

    private func addToCalendar(_ tasks: [TaskItem]) {
        let open = tasks.filter { Day.ok($0.date) && !store.isDone(task: $0.id) }
        Task { app.say(await CalendarExport.addBookingDays(open, tripTitle: store.tripInfo?.title ?? "Trippy")) }
    }
}
