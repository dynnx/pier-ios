import Foundation

/// Some sites ask every visitor to show they are a person before they answer. Only the reader can do that, in a window
/// of Pier's (`SiteCheckView`); what the site hands out for it then goes along with the extension's own requests.
final class SiteChecks: ForeignWebGate, @unchecked Sendable {
    static let shared = SiteChecks()

    private struct Pass: Codable {
        struct Cookie: Codable { var name: String, value: String, domain: String, path: String, expires: Date? }
        var cookies: [Cookie], userAgent: String, made: Date
    }
    private static let key = "site.checks"
    /// Sites with a check of their own as well, and the cookie that says it was passed.
    static let own = ["batcave.biz": "__guard_trust"]
    private let lock = NSLock()
    private var passes: [String: Pass]
    /// Sites that asked, by when they last did.
    private var asked: [String: (page: URL, at: Date)] = [:]

    private init() {
        passes = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Pass].self, from: $0) } ?? [:]
    }

    static func name(_ host: String?) -> String {
        let host = (host ?? "").lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Cloudflare's own word for "show that you are a person first".
    static func isCheck(_ http: HTTPURLResponse) -> Bool {
        http.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
    }

    // MARK: Requests

    /// Call with the lock held.
    private func pass(for host: String?) -> (site: String, pass: Pass)? {
        let host = Self.name(host)
        return passes.first { host == $0.key || host.hasSuffix("." + $0.key) }.map { ($0.key, $0.value) }
    }

    func ticket(for url: URL) -> ForeignWebTicket? {
        lock.withLock {
            guard let (_, pass) = pass(for: url.host) else { return nil }
            let cookies = pass.cookies.filter { ($0.expires ?? .distantFuture) > Date() }.compactMap { c -> HTTPCookie? in
                var about: [HTTPCookiePropertyKey: Any] = [.name: c.name, .value: c.value, .domain: c.domain, .path: c.path, .secure: "TRUE"]
                if let expires = c.expires { about[.expires] = expires }
                return HTTPCookie(properties: about)
            }
            return ForeignWebTicket(cookies: cookies, userAgent: pass.userAgent)
        }
    }

    /// Why the site didn't answer, when it was because it asks.
    func refusal(_ http: HTTPURLResponse) -> String? {
        guard let url = http.url, let host = url.host else { return nil }
        let site = Self.name(host)
        guard Self.isCheck(http) else {
            // Its own check comes as an ordinary page, so it only counts when the extension could do nothing with it.
            if Self.own[site] != nil { lock.withLock { asked[site] = (url, Date()) } }
            return nil
        }
        return lock.withLock {
            // Asks again right after it was shown: it won't be talked to by an app.
            if let (key, pass) = pass(for: host) {
                if Date().timeIntervalSince(pass.made) < 300 { return "\(site) still turns Pier away after the check." }
                passes[key] = nil
                save()
            }
            asked[site] = (url, Date())
            return Self.words(site)
        }
    }
    static func words(_ site: String) -> String { "\(site) wants to check that you are a person first." }

    /// The site that asked since `start`, if one did. Extensions often keep to themselves why they found nothing.
    func site(since start: Date) -> (name: String, page: URL)? {
        lock.withLock { asked.filter { $0.value.at >= start }.max { $0.value.at < $1.value.at }.map { ($0.key, $0.value.page) } }
    }

    // MARK: What the reader did

    func keep(_ cookies: [HTTPCookie], userAgent: String, for site: String) {
        lock.withLock {
            passes[site] = Pass(cookies: cookies.map { .init(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path, expires: $0.expiresDate) },
                                userAgent: userAgent, made: Date())
            asked[site] = nil
            save()
        }
    }
    /// Call with the lock held.
    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(passes), forKey: Self.key) }
}

/// The sites waiting for the reader, for the screens that can show it.
@MainActor @Observable
final class SiteCheckList {
    static let shared = SiteCheckList()
    struct Site: Identifiable, Equatable { var id: String, page: URL, source: String }
    private(set) var waiting: [Site] = []

    private init() {
        #if DEBUG
        // `-debugSiteCheck https://…`: as if an extension had been turned away there.
        if let page = UserDefaults.standard.string(forKey: "debugSiteCheck").flatMap(URL.init(string:)) { waiting = [Site(id: SiteChecks.name(page.host), page: page, source: "Example")] }
        #endif
    }

    func add(_ site: (name: String, page: URL), source: String) {
        guard !waiting.contains(where: { $0.id == site.name }) else { return }
        waiting.append(Site(id: site.name, page: site.page, source: source))
    }
    func passed(_ id: String) { waiting.removeAll { $0.id == id } }

    /// Does an extension's work, and says so when its site asked for the check. `isNothing` tells an empty answer.
    nonisolated static func watch<T>(_ source: String, isNothing: (T) -> Bool = { _ in false }, _ work: () async throws -> T) async throws -> T {
        let start = Date()
        func asked() async -> ForeignError? {
            guard let site = SiteChecks.shared.site(since: start) else { return nil }
            await MainActor.run { shared.add(site, source: source) }
            return ForeignError(message: "\(source): \(SiteChecks.words(site.name))")
        }
        do {
            let answer = try await work()
            if isNothing(answer), let problem = await asked() { throw problem }
            return answer
        } catch let e as ForeignError where e.message.hasSuffix("after the check.") { throw e } catch is CancellationError { throw CancellationError() } catch {
            throw await asked() ?? error
        }
    }
}
