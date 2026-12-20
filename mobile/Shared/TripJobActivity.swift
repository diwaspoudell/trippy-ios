import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// A planner job shown as a Live Activity (lock screen and Dynamic Island) while it works.
struct TripJobAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var step: String      // what it's doing now, or the result when finished
        var done: Int
        var total: Int
        var finished: Bool
        var failed: Bool
    }
    var goal: String
    var trip: String
}
#endif
