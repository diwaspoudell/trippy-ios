import Foundation
import UIKit
import UserNotifications
#if canImport(ActivityKit)
import ActivityKit
#endif

/// One step of a planner job, as the person sees it: a title, a one-line result, and a state.
struct JobStep: Codable, Hashable, Identifiable {
    enum State: String, Codable { case pending, running, done, failed }
    var id = UUID()
    var title: String
    var detail = ""
    var state: State = .pending
}

/// Live progress of one job: the planner and its tools report here, and the chat, the Plan tab
/// and the Live Activity follow along.
@MainActor
final class JobProgress {
    private weak var model: AskModel?
    let messageId: UUID
    private let activity: JobActivity

    init(model: AskModel, messageId: UUID, goal: String, trip: String) {
        self.model = model; self.messageId = messageId
        activity = JobActivity(goal: goal, trip: trip)
    }

    @discardableResult
    func begin(_ title: String, detail: String = "", beforeLast: Bool = false) -> UUID {
        let s = JobStep(title: title, detail: detail, state: .running)
        model?.updateJob(messageId) { m in
            if beforeLast, let i = m.steps.lastIndex(where: { $0.state == .running }) { m.steps.insert(s, at: i) } else { m.steps.append(s) }
        }
        sync()
        return s.id
    }
    func detail(_ id: UUID, _ text: String) {
        model?.updateJob(messageId) { m in if let i = m.steps.firstIndex(where: { $0.id == id }) { m.steps[i].detail = text } }
        sync()
    }
    func finish(_ id: UUID, _ detail: String? = nil, failed: Bool = false) {
        model?.updateJob(messageId) { m in
            if let i = m.steps.firstIndex(where: { $0.id == id }) {
                m.steps[i].state = failed ? .failed : .done
                if let detail { m.steps[i].detail = detail }
            }
        }
        sync()
    }
    func end(failed: Bool, summary: String) {
        sync(finished: true, failed: failed, summary: summary)
    }

    private func sync(finished: Bool = false, failed: Bool = false, summary: String? = nil) {
        guard let m = model?.messages.first(where: { $0.id == messageId }) else { return }
        let current = m.steps.last(where: { $0.state == .running }) ?? m.steps.last
        activity.update(step: summary ?? current.map { $0.detail.isEmpty ? $0.title : "\($0.title): \($0.detail)" } ?? "Starting",
                        done: m.steps.filter { $0.state == .done }.count, total: max(m.steps.count, 1), finished: finished, failed: failed)
    }
}

/// The Live Activity for a job (quietly does nothing where Live Activities are off).
@MainActor
final class JobActivity {
    #if canImport(ActivityKit)
    private var activity: Activity<TripJobAttributes>?
    #endif

    init(goal: String, trip: String) {
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = TripJobAttributes.ContentState(step: "Starting", done: 0, total: 1, finished: false, failed: false)
        activity = try? Activity.request(attributes: TripJobAttributes(goal: String(goal.prefix(120)), trip: trip),
                                         content: ActivityContent(state: state, staleDate: nil), pushType: nil)
        #endif
    }

    func update(step: String, done: Int, total: Int, finished: Bool, failed: Bool) {
        #if canImport(ActivityKit)
        guard let activity else { return }
        let state = TripJobAttributes.ContentState(step: String(step.prefix(140)), done: done, total: total, finished: finished, failed: failed)
        Task {
            if finished { await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(20 * 60))) }
            else { await activity.update(ActivityContent(state: state, staleDate: nil)) }
        }
        #endif
    }
}

enum JobNotice {
    /// Provisional: finished jobs arrive quietly in Notification Center, with no permission prompt;
    /// the person can promote them to alerts from there.
    static func prepare() {
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .provisional]) }
    }
    @MainActor
    static func finished(goal: String, summary: String, failed: Bool) {
        guard UIApplication.shared.applicationState != .active else { return }
        let c = UNMutableNotificationContent()
        c.title = failed ? "The planner couldn't finish" : "Your plan is ready"
        c.body = "\(goal.prefix(80)): \(summary)"
        c.sound = .default
        c.userInfo = ["tab": "ask"]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
