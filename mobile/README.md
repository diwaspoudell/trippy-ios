# Trippy for iOS (native)

A SwiftUI app, not a wrapper of the website. It shares the trips with the web app through the same
server API (`/api/sync`, `/api/trips`, `/api/places`, `/api/ai`, `/api/backup`), so the iPhone and
the web stay in step, but every screen is built from what iOS provides.

- Bundle ID `com.diwaspoudel.trippy` (same as the old wrapper), widget extension `com.diwaspoudel.trippy.widgets`,
  a shared keychain group `<team>.com.diwaspoudel.trippy.shared` (the widgets read a snapshot the app writes there; no App Group, which the API key can't set up). iOS 17+.
- Apple Maps feeds the place data and Apple's on-device model powers the planner chat. Trippy's server AI
  is only a fallback (iPhones without Apple Intelligence, or when the on-device model can't answer).

## Web screen to native

| Web | iOS |
| --- | --- |
| Welcome, trip switcher, join by link | SwiftUI welcome; trip menu in the toolbar; Join with a Paste button (no clipboard prompt); `trippy://` links and invite links open the app |
| Setup wizard | Sheet with Apple Maps city search (MKLocalSearch), DatePickers, names, optional diets and pairs, interests |
| Plan tab | List with the hero card, "Today" brief and "Add in your own words" (on-device model), AI draft guide, nudges, stays, day by day with swipe and context menus |
| Route for the day (Google Maps links) | MapKit routes (MKDirections walking lines, transit times), open each leg in Apple Maps |
| Map tab (OpenStreetMap / MapLibre) | MapKit map with category markers, neighborhood labels, map styles, long-press to add a place |
| Place search (OpenStreetMap) | Apple Maps search with type-ahead (MKLocalSearchCompleter); places saved with `src: "apple"` and Apple's id |
| Place facts and Google Maps link | Apple's own place card (hours, photos, reviews; iOS 18), Look Around, call and website in a Safari view, directions in Apple Maps |
| Photo walk | Start and end from your location, a saved place or Apple Maps; ranked by the server (Wikimedia Commons photo counts); drawn with MapKit |
| Ask tab | Apple's on-device model (Foundation Models) with tools: `searchPlaces` (Apple Maps), `tripData` (the saved trip), `travelTime` (Apple Maps ETA); server planner as fallback |
| Book tab, "Add to calendar" (.ics) | List with a progress gauge, swipe to tick; EventKit adds booking days to the calendar (write-only access); local notifications on the day a booking opens |
| People tab, diet cards | Travellers, pairs; diet cards full screen at full brightness; Apple's Translation framework translates the English on the phone (iOS 18) |
| Settings | Invite with the share sheet and a QR code, backups and restore, a copy of the trip via the share sheet |
| (none) | Widgets (home and lock screen: countdown, next up), Siri and Shortcuts (What's next, Add a trip idea, Open a section), background refresh |

Not carried over: the schematic train-line map. MapKit has no transit map style for apps, so the
iPhone shows Apple Maps with public transport points instead.

## On the phone, on the server

- On the iPhone: planner answers about the saved trip, place suggestions (Apple Maps), quick add, day brief,
  diet card translation, routes and travel times, nudges.
- On the server: photo walk ranking (Wikipedia, Wikimedia Commons, OSRM), public holidays (date.nager.at),
  backups, and the planner when the on-device model isn't available.

## Builds

`.github/workflows/ios-testflight.yml` generates the project with XcodeGen and builds on a GitHub Mac.
Pushes to other branches only compile (simulator, unsigned). A push to main, or a manual run, signs and
uploads to TestFlight; a manual run with "upload" off signs and exports without uploading. It needs the
repository secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` and `APPLE_TEAM_ID`. Build numbers are
`<run number>.<attempt>`; raise `MARKETING_VERSION` in `project.yml` for a new version.

## Local

`brew install xcodegen`, then `xcodegen generate` in this folder and open `Trippy.xcodeproj`.
