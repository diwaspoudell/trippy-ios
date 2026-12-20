import SwiftUI
import SafariServices

/// The bar every tab shares: the trip switcher on the left; "viewing as", sync and settings on the right.
struct TripChrome: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    var title: String

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { TripMenu() }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ViewAsMenu()
                    SyncBadge()
                    Button { app.showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
    }
}
extension View { func tripChrome(_ title: String) -> some View { modifier(TripChrome(title: title)) } }

struct TripMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    var body: some View {
        Menu {
            Section("Your trips") {
                ForEach(app.registry.trips) { t in
                    Button { if t.id != store.trip.id { app.open(tripId: t.id) } } label: {
                        if t.id == store.trip.id { Label(t.title.isEmpty ? "Untitled trip" : t.title, systemImage: "checkmark") }
                        else { Text(t.title.isEmpty ? (t.isLegacy ? "Shared trip (passcode)" : "Untitled trip") : t.title) }
                    }
                }
            }
            Button { app.showSetup = true } label: { Label("Start a new trip", systemImage: "plus") }
            Button { app.showJoin = true } label: { Label("Join a trip", systemImage: "person.badge.plus") }
        } label: {
            Image(systemName: "suitcase.rolling.fill")
                .symbolRenderingMode(.hierarchical)
                .accessibilityLabel("Your trips")
        }
    }
}

struct ViewAsMenu: View {
    @Environment(TripStore.self) private var store
    var body: some View {
        let v = store.viewAs
        Menu {
            Picker("Viewing as", selection: Binding(get: { store.viewAs }, set: { store.setViewAs($0) })) {
                Label("Everyone", systemImage: "person.3").tag("")
                ForEach(store.groups) { g in Label(g.name, systemImage: "person.2").tag(g.id) }
                ForEach(store.people) { p in Label(p.name, systemImage: "person").tag(p.id) }
            }
        } label: {
            if v.isEmpty { Image(systemName: "person.3") }
            else { Avatar(name: store.nameOf(v), seed: v, size: 26) }
        }
        .accessibilityLabel("Viewing as \(v.isEmpty ? "everyone" : store.nameOf(v))")
    }
}

struct SyncBadge: View {
    @Environment(TripStore.self) private var store
    @State private var showPass = false
    var body: some View {
        let s = store.status
        Button {
            if s == .passcode { showPass = true } else { store.sync() }
        } label: {
            switch s {
            case .syncing: ProgressView().controlSize(.small)
            case .offline: Image(systemName: store.pendingCount > 0 ? "icloud.slash.fill" : "icloud.slash").foregroundStyle(.secondary)
            case .error: Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
            case .passcode: Image(systemName: "lock.fill").foregroundStyle(.red)
            default: Image(systemName: "checkmark.icloud").foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(label(s))
        .sheet(isPresented: $showPass) { PasscodeView() }
    }
    private func label(_ s: TripStore.Status) -> String {
        switch s {
        case .syncing: "Syncing"
        case .offline: store.pendingCount > 0 ? "Offline, \(store.pendingCount) changes waiting" : "Offline"
        case .error: "Sync problem; changes are kept on this phone"
        case .passcode: "Locked; enter the passcode"
        default: "Synced"
        }
    }
}

/// Initials in a circle, coloured by a stable hue per person or pair.
struct Avatar: View {
    var name: String
    var seed: String
    var size: CGFloat = 32
    var body: some View {
        let hue = Double((seed.hashValueStable & 0x7fffffff) % 360) / 360
        Text(initials(name))
            .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color(hue: hue, saturation: 0.55, brightness: 0.75)))
            .accessibilityHidden(true)
    }
    private func initials(_ n: String) -> String {
        let parts = n.split(separator: " ").prefix(2)
        return parts.map { String($0.prefix(1)) }.joined().uppercased()
    }
}

extension String {
    /// A hash that stays the same between launches (Swift's hashValue doesn't).
    var hashValueStable: Int { unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) } }
}

struct WhoChip: View {
    @Environment(TripStore.self) private var store
    var who: [String]
    var body: some View {
        if !who.isEmpty {
            Text(store.whoLabel(who)).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
                .background(.tint.opacity(0.12), in: Capsule()).foregroundStyle(.tint)
        }
    }
}

struct AITag: View {
    var by: String
    var body: some View {
        if by == "ai" {
            Label("AI suggested", systemImage: "sparkles").labelStyle(.titleAndIcon).font(.caption2)
                .padding(.horizontal, 6).padding(.vertical, 2).background(Color.accentColor.opacity(0.12), in: Capsule()).foregroundStyle(Color.accentColor)
        }
    }
}

struct Tag: View {
    var text: String
    var color: Color = .secondary
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
        .background(color.opacity(0.13), in: Capsule()).foregroundStyle(color)
    }
}

/// A button that sends a question about what's on screen to the AI planner.
struct AskAIButton: View {
    @Environment(AppModel.self) private var app
    var question: String
    var label: String
    var prominent = false
    /// Run it as a background job and stay on this screen (Plan), instead of opening Ask.
    var background = false
    var body: some View {
        Button { if background { app.startInBackground(question) } else { app.ask(question) } } label: { Label(label, systemImage: "sparkles") }
            .buttonStyle(.bordered).controlSize(prominent ? .regular : .small)
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if let t = app.toast {
            HStack(spacing: 12) {
                Text(t.text).font(.subheadline).foregroundStyle(Color.primary).lineLimit(3)
                if let undo = t.undo {
                    Button("Undo") { undo(); app.toast = nil }.font(.subheadline.weight(.semibold))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
            .shadow(radius: 8, y: 2)
            .padding(.bottom, 64).padding(.horizontal)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: t.id) {
                try? await Task.sleep(for: .seconds(t.undo == nil ? 4 : 6))
                if app.toast?.id == t.id { withAnimation { app.toast = nil } }
            }
            .accessibilityAddTraits(.isStaticText)
        }
    }
}

/// Opens a web link inside the app (Safari view), as iOS apps do.
struct SafariLink: View {
    var title: String
    var url: URL
    @State private var show = false
    var body: some View {
        Button { show = true } label: { Label(title, systemImage: "safari") }
            .sheet(isPresented: $show) { SafariView(url: url).ignoresSafeArea() }
    }
}

struct SafariView: UIViewControllerRepresentable {
    var url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}

func safeURL(_ s: String) -> URL? {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://") { return URL(string: t) }
    if t.lowercased().hasPrefix("www.") { return URL(string: "https://" + t) }
    return nil
}
