# Trippy for iPhone

A native SwiftUI trip planner. Type where you're going and Trippy fills in the days: where to stay, what to see, where to eat, ordered by walking time. Place data comes from Apple Maps and the planning runs on the phone with Apple's on-device model.

- `mobile/` holds the app, its widgets and Live Activity, and the XcodeGen `project.yml`.
- Build locally: `brew install xcodegen`, then `xcodegen generate` in `mobile/` and open `Trippy.xcodeproj`. iOS 17 or later; Apple Intelligence features need a supported iPhone.
- Trips sync through the Trippy server API (`/api/trips`, `/api/sync`). `mobile/ci/mock_server.py` is a small in-memory stand-in used for simulator runs.
