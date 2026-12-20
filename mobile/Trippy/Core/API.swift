import Foundation

/// Trippy's own server (the same Vercel functions the web app uses). The app talks to it
/// directly; nothing about the server changes for the native app.
enum API {
    static let base: URL = {
        #if DEBUG
        // Test builds can point at a local server: launch with -TrippyAPIBase http://localhost:5173
        if let s = UserDefaults.standard.string(forKey: "TrippyAPIBase"), let u = URL(string: s) { return u }
        #endif
        return URL(string: "https://trippy-five-rho.vercel.app")!
    }()

    enum Failure: LocalizedError {
        case passcode            // 401: wrong or missing key
        case locked(minutes: Int) // too many wrong passcodes from this network
        case quota(String)       // a daily allowance ran out
        case server(String)
        case offline

        var errorDescription: String? {
            switch self {
            case .passcode: return "That trip's passcode or invite didn't work."
            case .locked(let m): return "Too many wrong passcodes from this network. Try again in \(m) minute\(m == 1 ? "" : "s")."
            case .quota(let s), .server(let s): return s
            case .offline: return "You're offline. This needs a connection."
            }
        }
    }

    static let offlineCodes: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost, .cannotConnectToHost]

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 125 // the AI planner can take up to two minutes
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    /// POST a JSON body to /api/<path> for a trip and return the JSON answer.
    static func post(_ path: String, body: JSONValue, trip: TripRef?) async throws -> JSONValue {
        var req = URLRequest(url: base.appendingPathComponent("api").appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if let trip {
            req.setValue(trip.key, forHTTPHeaderField: "x-trip-key")
            if !trip.id.isEmpty { req.setValue(trip.id, forHTTPHeaderField: "x-trip-id") }
        }
        req.httpBody = try JSONEncoder().encode(body)
        let data: Data, res: URLResponse
        do { (data, res) = try await session.data(for: req) }
        catch let e as URLError where offlineCodes.contains(e.code) { throw Failure.offline }
        catch let e as URLError where e.code == .timedOut {
            throw Failure.server(path == "ai" ? "The AI took too long to answer. Try again, or ask about one thing at a time." : "The server took too long. Try again.")
        }
        let status = (res as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        let err = json["error"]?.string
        if status == 401 { throw Failure.passcode }
        if status == 429 {
            if err == "locked" { throw Failure.locked(minutes: Int(json["retryMinutes"]?.double ?? 15)) }
            throw Failure.quota(err ?? "Today's allowance is used up. It resets tomorrow.")
        }
        guard (200..<300).contains(status) else {
            throw Failure.server(err ?? (json.isNull ? "Couldn't reach the server. Try again." : "The server answered \(status)."))
        }
        return json
    }

    /// Starts a new trip on the server: an id and a key, nothing else.
    static func createTrip() async throws -> TripRef {
        let out = try await post("trips", body: ["op": "create"], trip: nil)
        guard let id = out["trip"]?.string, let key = out["key"]?.string else { throw Failure.server("Couldn't create the trip.") }
        return TripRef(id: id, key: key, title: "")
    }
}
