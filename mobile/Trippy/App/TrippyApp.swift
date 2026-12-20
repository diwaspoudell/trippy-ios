import SwiftUI
import BackgroundTasks

@main
struct TrippyApp: App {
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var phase

    init() {
        Notifications.register()
        BackgroundRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .onOpenURL { url in handle(url) }
        }
        .onChange(of: phase) { _, p in
            switch p {
            case .active: app.store?.start()
            case .background: app.store?.stop(); app.writeSnapshot(); BackgroundRefresh.schedule()
            default: break
            }
        }
    }

    /// trippy://join/<code>, trippy://tab/<name>, and invite links shared to the app.
    private func handle(_ url: URL) {
        let s = url.absoluteString
        if Invite.parse(s) != nil {
            Task { if let err = await app.join(s) { app.say(err) } }
            return
        }
        if url.scheme == "trippy", url.host == "tab", let t = AppTab(rawValue: url.lastPathComponent) { app.tab = t }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    /// Test builds can open the earlier tabbed design (-TrippyClassic YES) to compare the two.
    private var classic: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "TrippyClassic")
        #else
        false
        #endif
    }

    var body: some View {
        @Bindable var app = app
        Group {
            if classic {
                if let store = app.store { TripTabs(store: store).id(store.trip.id) } else { WelcomeView() }
            } else {
                JourneyView().id(app.store?.trip.id ?? "new")
            }
        }
        .overlay(alignment: .bottom) { ToastView() }
        .sheet(isPresented: $app.showSetup) { SetupView() }
        .sheet(isPresented: $app.showJoin) { JoinView() }
    }
}

struct TripTabs: View {
    @Environment(AppModel.self) private var app
    let store: TripStore

    var body: some View {
        @Bindable var app = app
        // Three tabs. Bookings and people open over the Trip tab, from its header or a link.
        TabView(selection: Binding(get: { [.book, .people, .money].contains(app.tab) ? .plan : app.tab }, set: { app.tab = $0 })) {
            PlanView().tabItem { Label("Trip", systemImage: "suitcase") }.tag(AppTab.plan)
            TripMapView().tabItem { Label("Map", systemImage: "map") }.tag(AppTab.map)
            AskView().tabItem { Label("Ask", systemImage: "sparkles") }.tag(AppTab.ask)
        }
        .sheet(isPresented: Binding(get: { [.book, .people, .money].contains(app.tab) }, set: { if !$0 { app.tab = .plan } })) {
            Group {
                switch app.tab {
                case .people: PeopleView()
                case .money: ExpensesView()
                default: BookView()
                }
            }.environment(store)
        }
        .environment(store)
        .sheet(isPresented: $app.showSettings) { SettingsView().environment(store) }
        .sensoryFeedback(.selection, trigger: app.tab)
    }
}
