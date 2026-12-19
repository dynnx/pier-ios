import Foundation

// Add-ons made for other apps (Nuvio, Seanime, Sora, Mangayomi, LNReader). The files in this folder use Foundation and
// JavaScriptCore only and know nothing else of Harbor, so the iPhone and Apple TV apps share them unchanged.

struct ForeignError: LocalizedError, Equatable {
    var message: String
    var timedOut = false
    /// This device has no connection, which says nothing about the add-on.
    var isOffline = false
    var errorDescription: String? { message }
}

/// What a site gave the person using Harbor after it checked on them, for requests to that site.
struct ForeignWebTicket: Sendable {
    var cookies: [HTTPCookie], userAgent: String
}
/// Knows the sites that check on their visitors first. Without one, such a site is just an error.
protocol ForeignWebGate: Sendable {
    func ticket(for url: URL) -> ForeignWebTicket?
    func refusal(_ http: HTTPURLResponse) -> String?
}

/// The web as an add-on sees it: public addresses only, small answers only, and cookies of its own.
final class ForeignWeb: @unchecked Sendable {
    enum Redirect: String { case follow, manual, error }

    struct Request {
        var url: String
        var method = "GET"
        var headers: [String: String] = [:]
        var body: Data?
        var redirect = Redirect.follow
        var timeout: TimeInterval = 30
        /// For an add-on that named the addresses it uses and keeps its own cookies: asked about every address, those it
        /// is redirected to included. Its answers come with all their headers.
        var allows: (@Sendable (String) async -> Bool)?
    }
    struct Answer {
        var status: Int
        /// Lower-case names. Only what an add-on may see: never cookies, unless it keeps its own.
        var headers: [String: String]
        var body: Data
        var url: URL
        var isOK: Bool { (200..<300).contains(status) }
        var text: String { ForeignWeb.text(body, type: headers["content-type"]) }
    }

    /// The largest answer an extension of this kind may get. Some novel sites send a whole book's list as one page, and an
    /// Aidoku source is a whole program.
    static func limit(_ format: String) -> Int { (format == "lnreader" || format == "harbor-ebook" ? 16 : format == "aidoku" ? 12 : 8) * 1024 * 1024 }
    /// Sites serve their ordinary pages to a browser.
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
    private static let shown: Set<String> = ["location", "link", "etag", "date", "last-modified", "retry-after", "server", "vary", "age", "expires", "cache-control"]

    private let session: URLSession
    private let permits: @Sendable (URL) -> Bool
    private let limit: Int
    private let gate: (any ForeignWebGate)?
    private static let lookups: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 6
        q.qualityOfService = .userInitiated
        return q
    }()

    /// `permits` lets an address through that isn't public. Only tests with a server on this machine use it.
    init(limit: Int = ForeignWeb.limit(""), gate: (any ForeignWebGate)? = nil, permits: @escaping @Sendable (URL) -> Bool = { _ in false }) {
        self.limit = limit
        self.gate = gate
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 6
        c.timeoutIntervalForResource = 60
        c.waitsForConnectivity = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c)
        self.permits = permits
    }
    deinit { session.invalidateAndCancel() }

    func send(_ r: Request) async throws -> Answer {
        guard let url = Self.address(r.url) else { throw ForeignError(message: "invalid web address") }
        if let refusal = await refusal(url, r.allows) { throw ForeignError(message: refusal) }
        var req = URLRequest(url: url, timeoutInterval: min(max(r.timeout, 1), 60))
        req.httpMethod = r.method.uppercased()
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in r.headers where Self.isHeader(name, value) {
            req.setValue(value, forHTTPHeaderField: name)
            if name.lowercased() == "cookie" { req.httpShouldHandleCookies = false }
        }
        if r.allows != nil { req.httpShouldHandleCookies = false }
        if let ticket = gate?.ticket(for: url) { Self.show(ticket, on: &req, keptBy: session.configuration.httpCookieStorage) }
        let reads = req.httpMethod == "GET" || req.httpMethod == "HEAD"
        if !reads { req.httpBody = r.body }
        var answer = try await load(req, r)
        // Sites drop the odd request. Ask a plain read once more before the add-on sees a failure.
        if reads, [502, 503, 504].contains(answer.status) {
            try await Task.sleep(nanoseconds: 700_000_000)
            answer = try await load(req, r)
        }
        return answer
    }

    /// The ticket goes with the browser it was given to. Cookies the add-on sends itself stay beside it.
    static func show(_ ticket: ForeignWebTicket, on req: inout URLRequest, keptBy storage: HTTPCookieStorage?) {
        req.setValue(ticket.userAgent, forHTTPHeaderField: "User-Agent")
        if req.httpShouldHandleCookies, let storage { return ticket.cookies.forEach(storage.setCookie) }
        let names = Set(ticket.cookies.map(\.name))
        let own = (req.value(forHTTPHeaderField: "Cookie") ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { c in !c.isEmpty && !names.contains(String(c.prefix { $0 != "=" })) }
        req.httpShouldHandleCookies = false
        req.setValue((own + ticket.cookies.map { "\($0.name)=\($0.value)" }).joined(separator: "; "), forHTTPHeaderField: "Cookie")
    }

    private func load(_ req: URLRequest, _ r: Request) async throws -> Answer {
        let loader = Loader(web: self, redirect: r.redirect, allows: r.allows)
        let task = session.dataTask(with: req)
        task.delegate = loader
        // The request's own limit only covers silence; a slow trickle must end as well.
        let alarm = DispatchWorkItem { loader.stop(task, ForeignError(message: "the site took too long to answer")) }
        DispatchQueue.global().asyncAfter(deadline: .now() + req.timeoutInterval, execute: alarm)
        defer { alarm.cancel() }
        let (data, http) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { loader.begin(task, $0) }
        } onCancel: { loader.stop(task, CancellationError()) }
        if let refusal = gate?.refusal(http) { throw ForeignError(message: refusal) }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            let name = "\(k)".lowercased()
            if r.allows != nil || name.hasPrefix("content-") || Self.shown.contains(name) { headers[name] = "\(v)" }
        }
        if r.allows != nil {
            let cookies = loader.cookies + Self.cookies(http)
            headers["set-cookie"] = cookies.isEmpty ? nil : cookies.joined(separator: "\n")
        }
        return Answer(status: http.statusCode, headers: headers, body: data, url: http.url ?? req.url!)
    }

    /// "name=value" each. Foundation joins several Set-Cookie lines with commas; only HTTPCookie can take them apart again.
    private static func cookies(_ http: HTTPURLResponse) -> [String] {
        guard let url = http.url, let fields = http.allHeaderFields as? [String: String] else { return [] }
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).map { "\($0.name)=\($0.value)" + ($0.domain.hasPrefix(".") ? "; Domain=\($0.domain)" : "") }
    }

    private final class Loader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let web: ForeignWeb, redirect: Redirect, allows: (@Sendable (String) async -> Bool)?
        private let lock = NSLock()
        private var waiting: CheckedContinuation<(Data, HTTPURLResponse), Error>?
        private var data = Data()
        private var failure: Error?
        private var hops = 0, kept: [String] = []
        /// Those set along the way, when the add-on keeps its own.
        var cookies: [String] { lock.withLock { kept } }

        init(web: ForeignWeb, redirect: Redirect, allows: (@Sendable (String) async -> Bool)?) { self.web = web; self.redirect = redirect; self.allows = allows }

        func begin(_ task: URLSessionTask, _ c: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
            let failure = lock.withLock { () -> Error? in
                if self.failure == nil { waiting = c }
                return self.failure
            }
            if let failure { c.resume(throwing: failure); task.cancel() } else { task.resume() }
        }
        func stop(_ task: URLSessionTask, _ error: Error) {
            lock.withLock { if failure == nil { failure = error } }
            task.cancel()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            switch redirect {
            case .manual: completionHandler(nil)
            case .error:
                stop(task, ForeignError(message: "unexpected redirect"))
                completionHandler(nil)
            case .follow:
                var request = request
                if allows != nil {
                    let count = lock.withLock { () -> Int in hops += 1; kept += ForeignWeb.cookies(response); return hops }
                    if count > 6 { stop(task, ForeignError(message: "too many redirects")); return completionHandler(nil) }
                    if ForeignWeb.origin(response.url) != ForeignWeb.origin(request.url) {
                        for name in ["Cookie", "Authorization"] { request.setValue(nil, forHTTPHeaderField: name) }
                    }
                }
                let next = request
                Task {
                    let refusal: String? = if let url = next.url, ForeignWeb.address(url.absoluteString) != nil { await web.refusal(url, allows) } else { "invalid web address" }
                    if let refusal { stop(task, ForeignError(message: refusal)) }
                    completionHandler(refusal == nil ? next : nil)
                }
            }
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            if response.expectedContentLength > Int64(web.limit) { stop(dataTask, ForeignError(message: "the answer is too large")) }
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let tooLarge = lock.withLock { () -> Bool in
                guard data.count + chunk.count <= web.limit else { return true }
                data.append(chunk)
                return false
            }
            if tooLarge { stop(dataTask, ForeignError(message: "the answer is too large")) }
        }
        /// A name can answer with another address between the check and the connection, so the address in use counts too.
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            for step in metrics.transactionMetrics where !step.isProxyConnection {
                if let address = step.remoteAddress, !ForeignWeb.isPublic(address: address), let url = step.request.url, !web.permits(url) {
                    stop(task, ForeignError(message: ForeignWeb.privateAddress))
                }
            }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (c, data, failure) = lock.withLock { () -> (CheckedContinuation<(Data, HTTPURLResponse), Error>?, Data, Error?) in
                defer { waiting = nil }
                return (waiting, self.data, self.failure)
            }
            if let failure { c?.resume(throwing: failure) }
            else if let http = task.response as? HTTPURLResponse, error == nil { c?.resume(returning: (data, http)) }
            else {
                let code = (error as? URLError)?.code
                c?.resume(throwing: ForeignError(message: code == .timedOut ? "the site took too long to answer" : error?.localizedDescription ?? "the site didn't answer",
                                                 isOffline: code == .notConnectedToInternet || code == .networkConnectionLost || code == .dataNotAllowed))
            }
        }
    }

    // MARK: Addresses

    static let privateAddress = "extensions can't reach addresses on your own network"

    /// Text as an add-on wrote it, with spaces and letters the web address rules don't allow encoded.
    static func address(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return nil }
        return url
    }

    private static func isHeader(_ name: String, _ value: String) -> Bool {
        let name = name.lowercased()
        return !name.isEmpty && !["host", "content-length", "connection", "transfer-encoding", "proxy-authorization"].contains(name)
            && name.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 32 && $0 != ":" } && !value.contains { $0.isNewline }
    }

    func isAllowed(_ url: URL) -> Bool { permits(url) }

    private static func origin(_ url: URL?) -> String { "\(url?.scheme ?? "")://\(url?.host ?? ""):\(url?.port ?? 0)".lowercased() }

    private func refusal(_ url: URL, _ allows: (@Sendable (String) async -> Bool)?) async -> String? {
        if let allows, await !allows(url.absoluteString) { return "not-allowed: \(url.host ?? "") isn't among the addresses this add-on named" }
        if permits(url) { return nil }
        guard let host = url.host, Self.isPublic(host: host) else { return Self.privateAddress }
        return await Self.resolvesPublicly(host) ? nil : Self.privateAddress
    }

    /// What the name says, without asking anyone: names only a home network answers, and addresses written as numbers.
    static func isPublic(host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if h == "localhost" || [".localhost", ".local", ".lan", ".internal", ".home", ".home.arpa", ".test"].contains(where: h.hasSuffix) { return false }
        if h.contains(":") { return isPublic(address: h) }
        guard h.contains(".") else { return false }     // single names, and one number standing in for an address
        // "127.1", "0x7f.0.0.1" and "0177.0.0.1" are addresses too.
        if h.split(separator: ".").last?.first?.isNumber == true {
            var v4 = in_addr()
            guard inet_aton(h, &v4) != 0 else { return false }
            return withUnsafeBytes(of: &v4) { isPublic(v4: Array($0)) }
        }
        return true
    }

    /// An address as numbers: "10.0.0.1", "fe80::1%en0".
    static func isPublic(address: String) -> Bool {
        let a = String(address.split(separator: "%", omittingEmptySubsequences: false)[0])
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, a, &v4) == 1 { return withUnsafeBytes(of: &v4) { isPublic(v4: Array($0)) } }
        if inet_pton(AF_INET6, a, &v6) == 1 { return withUnsafeBytes(of: &v6) { isPublic(v6: Array($0)) } }
        return false
    }

    private static func isPublic(v4 b: [UInt8]) -> Bool {
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168), (172, 16...31), (100, 64...127): false
        case (192, 0): b[2] != 0
        default: b[0] < 224
        }
    }

    private static func isPublic(v6 b: [UInt8]) -> Bool {
        if b[0..<10].allSatisfy({ $0 == 0 }) {
            // "::", "::1", "::a.b.c.d" and "::ffff:a.b.c.d"
            if b[10] == 0xff && b[11] == 0xff || b[10] == 0 && b[11] == 0 { return b[12...].contains { $0 != 0 } && isPublic(v4: Array(b[12...])) }
            return false
        }
        if b[0..<12] == [0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0] { return isPublic(v4: Array(b[12...])) }
        if b[0] == 0x20, b[1] == 0x02 { return isPublic(v4: Array(b[2..<6])) }
        return !(b[0] == 0xff || b[0] & 0xfe == 0xfc || b[0] == 0xfe && b[1] & 0x80 == 0x80)
    }

    /// A public name can still lead to a private address. A name nobody knows is left for the request itself to report.
    private static func resolvesPublicly(_ host: String) async -> Bool {
        await withCheckedContinuation { c in
            lookups.addOperation {
                var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
                hints.ai_socktype = SOCK_STREAM
                defer { if let list { freeaddrinfo(list) } }
                guard getaddrinfo(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), nil, &hints, &list) == 0 else { return c.resume(returning: true) }
                var next = list
                while let info = next {
                    let family = info.pointee.ai_family
                    if let a = info.pointee.ai_addr {
                        if family == AF_INET {
                            var v4 = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                            if !withUnsafeBytes(of: &v4, { isPublic(v4: Array($0)) }) { return c.resume(returning: false) }
                        } else if family == AF_INET6 {
                            var v6 = a.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                            if !withUnsafeBytes(of: &v6, { isPublic(v6: Array($0)) }) { return c.resume(returning: false) }
                        }
                    }
                    next = info.pointee.ai_next
                }
                c.resume(returning: true)
            }
        }
    }

    // MARK: Text

    static func text(_ data: Data, type: String?) -> String {
        if let name = type?.range(of: #"(?i)charset\s*=\s*"?[\w-]+"#, options: .regularExpression).map({ type![$0] })?
            .split(separator: "=").last?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")), name.lowercased() != "utf-8" {
            let code = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if code != kCFStringEncodingInvalidId,
               let s = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(code))) { return s }
        }
        return String(decoding: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }
}
