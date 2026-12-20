import Foundation
import CoreLocation
import EventKit
import UserNotifications
import BackgroundTasks
import WidgetKit

/// Where the traveller is, when they ask for it (When In Use only).
@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    static let shared = LocationService()
    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<LatLon?, Never>] = []
    private(set) var last: LatLon?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        if let l = manager.location { last = LatLon(coordinate: l.coordinate) }
    }

    func current() async -> LatLon? {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted { return nil }
        return await withCheckedContinuation { c in
            waiting.append(c)
            manager.requestLocation()
        }
    }

    private func finish(_ ll: LatLon?) {
        if let ll { last = ll }
        let w = waiting; waiting = []
        w.forEach { $0.resume(returning: ll) }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        let ll = locs.last.map { LatLon(coordinate: $0.coordinate) }
        Task { @MainActor in self.finish(ll) }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in
            if s == .authorizedWhenInUse || s == .authorizedAlways { if !self.waiting.isEmpty { self.manager.requestLocation() } }
            else if s == .denied || s == .restricted { self.finish(nil) }
        }
    }
}

/// Booking days into the phone's own calendar (write-only access: Trippy never reads it).
enum CalendarExport {
    @MainActor
    static func addBookingDays(_ tasks: [TaskItem], tripTitle: String) async -> String {
        let store = EKEventStore()
        let granted: Bool
        if #available(iOS 17.0, *) { granted = (try? await store.requestWriteOnlyAccessToEvents()) ?? false }
        else { granted = false }
        guard granted else { return "Trippy needs calendar access to add these. You can allow it in Settings." }
        var added = 0
        for t in tasks {
            guard let day = Day.date(t.date) else { continue }
            let e = EKEvent(eventStore: store)
            e.title = "Booking: \(t.title)"
            e.notes = [t.text, t.linkURL].filter { !$0.isEmpty }.joined(separator: "\n") + "\n\nFrom \(tripTitle) in Trippy"
            e.isAllDay = true
            e.startDate = Calendar.current.startOfDay(for: day)
            e.endDate = Calendar.current.date(byAdding: .day, value: 1, to: e.startDate)
            e.addAlarm(EKAlarm(relativeOffset: -12 * 3600))
            if let u = safeURL(t.linkURL) { e.url = u }
            e.calendar = store.defaultCalendarForNewEvents
            if (try? store.save(e, span: .thisEvent)) != nil { added += 1 }
        }
        return added == 0 ? "Nothing to add: no open booking has a date." : "Added \(added) booking day\(added == 1 ? "" : "s") to your calendar."
    }
}

/// A reminder on the morning a booking opens, on this phone.
enum Notifications {
    static func register() { UNUserNotificationCenter.current().delegate = NotificationDelegate.shared }

    static func remind(_ t: TaskItem, tripTitle: String) async -> String {
        let c = UNUserNotificationCenter.current()
        guard (try? await c.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return "Allow notifications for Trippy in Settings to get this reminder." }
        guard let day = Day.date(t.date) else { return "This task has no date." }
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: day)
        comps.hour = 9
        let content = UNMutableNotificationContent()
        content.title = "Booking opens today"
        content.body = t.title
        content.subtitle = tripTitle
        content.sound = .default
        content.userInfo = ["tab": "book"]
        let req = UNNotificationRequest(identifier: "task-\(t.id)", content: content, trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
        do { try await c.add(req) } catch { return "Couldn't set the reminder." }
        return "You'll get a reminder at 9 AM on \(Day.fmt(t.date))."
    }
    static func cancel(_ taskId: String) { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["task-\(taskId)"]) }
    static func pending() async -> Set<String> {
        Set(await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier))
    }
}

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let tab = (r.notification.request.content.userInfo["tab"] as? String).flatMap(AppTab.init(rawValue:))
        if let tab { await MainActor.run { AppModel.shared.tab = tab } }
    }
}

/// Picks up the group's changes now and then while the app is closed, so the widgets stay current.
enum BackgroundRefresh {
    static let id = "com.diwaspoudel.trippy.refresh"
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            schedule()
            let work = Task { @MainActor in
                if let s = AppModel.shared.store { await s.sync().value; AppModel.shared.writeSnapshot() }
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }
    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 2 * 3600)
        try? BGTaskScheduler.shared.submit(r)
    }
}
