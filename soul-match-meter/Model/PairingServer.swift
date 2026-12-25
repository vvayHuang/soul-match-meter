import Foundation

/// The pairing server: Supabase, called over plain HTTP with no library — the
/// same calls as the web version's `backend.js`, so a phone and a browser can
/// pair with each other.
///
/// The phone signs in anonymously once and keeps its session, so the server
/// knows which rounds are its own. Nobody signs up and nothing personal is
/// sent. The rules live in the database (`supabase/migrations`): who may join
/// a round, a serial used once, 24 hours to answer.
///
/// Every call returns the function's answer, `ok` or an `error`, or nil when
/// it is worth another try (offline, rate-limited or the server is down).
/// Nothing here throws.
enum PairingServer {
    private static let base = "https://nsxggyyvompomyyyvrjj.supabase.co"
    /// The project's publishable key. It is public by design: it lets the app
    /// sign in anonymously and call the functions the database allows, no more.
    private static let publishableKey = "sb_publishable_s7-sfniJt1VT8_hpaciwmg_pOreu-7o"

    /// One of the database functions' answers. Which fields are set depends on
    /// the function; see the comments on each call below.
    struct Answer: Decodable, Equatable {
        let ok: Bool
        var error: String? = nil
        var id: String? = nil
        var status: String? = nil
        var hostCode: String? = nil
        var guestCode: String? = nil
        var hostHeat: String? = nil
        var guestHeat: String? = nil
        var finishedAt: String? = nil
    }

    private static let urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    // MARK: A (host)

    /// A finished measuring: open a round for their serial, with their heat
    /// grid when the pair photo is on. `id` on success; `code_taken` asks for
    /// another serial, `too_many` to wait.
    static func create(code: String, heat: String?) async -> Answer? {
        await rpc("create_pairing", ["p_code": code, "p_heat": heat])
    }

    /// How A's round is going: `status`, plus `guestCode`, `guestHeat` and
    /// `finishedAt` once it is done.
    static func status(id: String) async -> Answer? {
        await rpc("pairing_status", ["p_id": id])
    }

    /// A ends the round. `error: done` when B got there first.
    static func cancel(id: String, pressed: Bool = false) async -> Answer? {
        await rpc("cancel_pairing", ["p_id": id], pressed: pressed)
    }

    // MARK: B (guest)

    /// B entered a serial: `id` and `hostCode`, or not_found, own_code, used,
    /// gone or too_many.
    static func join(code: String) async -> Answer? {
        await rpc("join_pairing", ["p_code": code], pressed: true)
    }

    /// B walked away before finishing: the serial is free again.
    static func leave(id: String) async {
        _ = await rpc("leave_pairing", ["p_id": id])
    }

    /// B finished measuring: `hostHeat` when both had the pair photo on, or
    /// ended or used.
    static func finish(id: String, code: String, heat: String?) async -> Answer? {
        await rpc("finish_pairing", ["p_id": id, "p_code": code, "p_heat": heat])
    }

    // MARK: Calls

    /// Calls one of the database's functions, once more with a fresh token if
    /// the first is turned away.
    private static func rpc(_ name: String, _ args: [String: String?], pressed: Bool = false) async -> Answer? {
        // A nil value goes out as JSON null.
        let body = args.mapValues { $0.map { $0 as Any } ?? NSNull() }
        for attempt in 0..<2 {
            guard let token = try? await token(pressed: pressed),
                  let response = await post("/rest/v1/rpc/\(name)", token: token, body: body) else { return nil }
            if response.status == 401 && attempt == 0 {
                // The token was revoked or ran out early: refresh it and go again.
                stored?.expiresAt = 0
                continue
            }
            if retry(response.status) { return nil }
            guard (200..<300).contains(response.status) else { return Answer(ok: false, error: "http_\(response.status)") }
            return (try? decoder.decode(Answer.self, from: response.data)) ?? Answer(ok: false, error: "bad_answer")
        }
        return nil
    }

    private struct Response {
        let status: Int
        let data: Data
        /// Seconds the server asked to wait, when it said.
        let retryAfter: TimeInterval?
    }

    /// Posts to the server. Nil when it never answered.
    private static func post(_ path: String, token: String?, body: [String: Any]) async -> Response? {
        guard let url = URL(string: base + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await urlSession.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        return Response(status: http.statusCode, data: data, retryAfter: retryAfter)
    }

    private static func retry(_ status: Int) -> Bool {
        status == 429 || status >= 500
    }

    // MARK: Anonymous session

    /// The session kept between launches. Kept with the app's own data, so
    /// deleting the app deletes it too.
    private struct Stored: Codable {
        let accessToken: String
        let refreshToken: String
        /// Seconds since 1970.
        var expiresAt: TimeInterval
    }

    private static let storedKey = "meter.session.v1"
    /// Refresh a little before the access token runs out.
    private static let early: TimeInterval = 60

    private static var stored: Stored? = loadStored() {
        didSet { saveStored() }
    }

    private static func loadStored() -> Stored? {
        guard let data = UserDefaults.standard.data(forKey: storedKey) else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: data)
    }

    private static func saveStored() {
        if let stored, let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: storedKey)
        } else {
            UserDefaults.standard.removeObject(forKey: storedKey)
        }
    }

    /// One sign-in at a time; everyone else waits on the same one.
    private static var signingIn: Task<String, Error>?

    /// After a sign-in fails, the next waits: 15 s, doubling up to 10 minutes,
    /// or longer when the server says so. Supabase lets one address make only
    /// so many anonymous sign-ins an hour, and a phone that kept asking every
    /// few seconds in the background would use them all up. Someone pressing a
    /// button waits only the first 15 s.
    private static let firstWait: TimeInterval = 15
    private static let longestWait: TimeInterval = 10 * 60

    private struct Wait {
        var failures = 0
        var at: TimeInterval = 0
        var until: TimeInterval = 0
    }

    private static var wait = Wait()

    private struct SignInFailed: Error {
        var retryAfter: TimeInterval? = nil
    }

    /// Someone pressed 重試: a sign-in that failed waits only as long as it
    /// would for a pressed button, not the whole backoff.
    static func hurry() {
        wait.until = min(wait.until, wait.at + firstWait)
    }

    private static func token(pressed: Bool) async throws -> String {
        if let signingIn { return try await signingIn.value }
        let task = Task { try await signIn(pressed: pressed) }
        signingIn = task
        defer { signingIn = nil }
        return try await task.value
    }

    /// A fresh access token: the one kept, refreshed when it is about to run
    /// out, or a new anonymous sign-in when there is none or the old one was
    /// revoked. Throws when the server can't be reached; the caller tries
    /// again later.
    private static func signIn(pressed: Bool) async throws -> String {
        let now = Date.now.timeIntervalSince1970
        if let stored, stored.expiresAt - early > now { return stored.accessToken }
        // Still waiting after a failed one: don't ask yet.
        let until = pressed ? wait.at + firstWait : wait.until
        if wait.failures > 0 && now < until { throw SignInFailed() }
        do {
            let token = try await signInNow()
            wait = Wait()
            return token
        } catch {
            let failures = wait.failures + 1
            var next = min(longestWait, firstWait * pow(2, Double(failures - 1)))
            if let asked = (error as? SignInFailed)?.retryAfter, asked > 0 {
                next = max(next, min(asked, 60 * 60))
            }
            let at = Date.now.timeIntervalSince1970
            wait = Wait(failures: failures, at: at, until: at + next)
            throw error
        }
    }

    private struct Tokens: Decodable {
        let accessToken: String?
        let refreshToken: String?
        let expiresAt: TimeInterval?
        let expiresIn: TimeInterval?
    }

    /// The session in an auth answer, or nil.
    private static func parseStored(_ data: Data) -> Stored? {
        guard let tokens = try? decoder.decode(Tokens.self, from: data),
              let access = tokens.accessToken, let refresh = tokens.refreshToken else { return nil }
        let expiresAt = tokens.expiresAt ?? Date.now.timeIntervalSince1970 + (tokens.expiresIn ?? 3600)
        return Stored(accessToken: access, refreshToken: refresh, expiresAt: expiresAt)
    }

    private static func signInNow() async throws -> String {
        if let kept = stored {
            guard let response = await post(
                "/auth/v1/token?grant_type=refresh_token", token: nil, body: ["refresh_token": kept.refreshToken]
            ) else { throw SignInFailed() }
            if (200..<300).contains(response.status), let next = parseStored(response.data) {
                stored = next
                return next.accessToken
            }
            if retry(response.status) { throw SignInFailed(retryAfter: response.retryAfter) }
            // The refresh token is no good any more: start over as someone new.
            stored = nil
        }
        guard let response = await post("/auth/v1/signup", token: nil, body: ["data": [String: Any]()]) else {
            throw SignInFailed()
        }
        guard (200..<300).contains(response.status), let next = parseStored(response.data) else {
            throw SignInFailed(retryAfter: response.retryAfter)
        }
        stored = next
        return next.accessToken
    }
}
