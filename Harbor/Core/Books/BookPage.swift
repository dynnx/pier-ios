import Foundation
import WebKit

/// How a book looks on the screen.
struct BookLook: Codable, Equatable, Sendable {
    enum Paper: String, Codable, CaseIterable, Identifiable, Sendable {
        case light, sepia, dark
        var id: String { rawValue }
        var name: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        var page: String { switch self { case .light: "#ffffff"; case .sepia: "#f5ecd9"; case .dark: "#121214" } }
        var text: String { switch self { case .light: "#1c1c1e"; case .sepia: "#4a3a28"; case .dark: "#d6d4cf" } }
        var link: String { switch self { case .light: "#8a5a00"; case .sepia: "#8a4b1c"; case .dark: "#e0a33e" } }
        var isDark: Bool { self == .dark }
    }
    static let sizes = 70...220
    var paper: Paper = .dark
    /// Percent of the normal size.
    var size = 100
    var serif = true
    /// Tenths: 16 is 1.6 lines.
    var spacing = 16
}

/// The page the reader shows: safe HTML from `BookHTML` in a plain layout that may load nothing from outside.
enum BookPaper {
    static let scheme = "harborbook"

    static func part(_ n: Int, anchor: String? = nil) -> URL {
        var c = URLComponents()
        c.scheme = scheme; c.host = "part"; c.path = "/\(n)"; c.fragment = anchor
        return c.url!
    }

    /// The part and the anchor a link in a book leads to.
    static func target(_ url: URL) -> (part: Int, anchor: String?)? {
        guard url.scheme == scheme, url.host == "part", let n = Int(url.lastPathComponent) else { return nil }
        return (n, url.fragment(percentEncoded: false)?.nilIfEmpty)
    }

    /// Nothing but pictures from the book and the page's own style: no scripts, no frames, no forms, nothing from the web.
    static let policy = "default-src 'none'; img-src \(scheme):; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    static func document(_ body: String, title: String?, look: BookLook, next: Bool) -> String {
        let p = look.paper
        let font = look.serif ? "ui-serif, Georgia, serif" : "-apple-system, sans-serif"
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(policy)">\
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"><style>
        :root { color-scheme: \(p.isDark ? "dark" : "light"); }
        html { -webkit-text-size-adjust: none; background: \(p.page); }
        body { margin: 0 auto; max-width: 40em; padding: calc(env(safe-area-inset-top) + 60px) 22px calc(env(safe-area-inset-bottom) + 76px); color: \(p.text); background: \(p.page);
          font: \(Double(look.size) * 0.18)px/\(Double(look.spacing) / 10) \(font); overflow-wrap: break-word; hyphens: auto; -webkit-hyphens: auto; }
        p { margin: 0 0 .9em; } h1, h2, h3, h4 { line-height: 1.25; hyphens: none; -webkit-hyphens: none; margin: 1.2em 0 .6em; } h1 { font-size: 1.5em; } h2 { font-size: 1.3em; } h3 { font-size: 1.15em; }
        img { max-width: 100%; height: auto; display: block; margin: 1em auto; } a { color: \(p.link); text-decoration: none; }
        pre, code { white-space: pre-wrap; font-size: .88em; } table { border-collapse: collapse; max-width: 100%; display: block; overflow-x: auto; } td, th { padding: .3em .5em; border: 1px solid \(p.text)33; }
        blockquote { margin: 1em 0 1em 1em; padding-left: .8em; border-left: 2px solid \(p.text)33; } hr { border: 0; border-top: 1px solid \(p.text)33; margin: 2em 20%; }
        ::highlight(\(ReadAloudPage.mark)) { background-color: \(p.link)\(p.isDark ? "4d" : "38"); }
        .harbor-next { margin-top: 3em; text-align: center; hyphens: none; }
        .harbor-next a { display: inline-block; padding: .7em 1.4em; border-radius: 99px; background: \(p.text)14; font: 600 16px -apple-system, sans-serif; }
        </style></head><body>\(heading(title))\(body)\(next ? "<p class=\"harbor-next\"><a href=\"\(scheme)://go/next\">Next chapter</a></p>" : "")</body></html>
        """
    }

    static func heading(_ title: String?) -> String { title.map { "<h1>\(BookHTML.escape($0))</h1>" } ?? "" }

    /// A web view setup where a page can run nothing and keep nothing.
    @MainActor static func configuration(_ source: BookPaperSource) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.setURLSchemeHandler(source, forURLScheme: scheme)
        return c
    }
}

/// Answers the reader's web view with the open part and the pictures of the book, and with nothing else.
@MainActor
final class BookPaperSource: NSObject, WKURLSchemeHandler {
    /// The whole document of a part.
    var page: (Int) async -> String? = { _ in nil }
    var picture: @Sendable (String) async -> (data: Data, type: String)? = { _ in nil }
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        guard let url = urlSchemeTask.request.url else { urlSchemeTask.didFailWithError(URLError(.badURL)); return }
        running[id] = Task {
            var answer: (data: Data, type: String)?
            if let target = BookPaper.target(url) {
                answer = await page(target.part).map { (Data($0.utf8), "text/html; charset=utf-8") }
            } else if url.host == "book" {
                let find = picture, path = String(url.path(percentEncoded: false).dropFirst())
                answer = await Task.detached { await find(path) }.value
            }
            guard !Task.isCancelled, running[id] != nil else { return }
            running[id] = nil
            guard let answer, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": answer.type, "Content-Length": String(answer.data.count), "Content-Security-Policy": BookPaper.policy, "X-Content-Type-Options": "nosniff",
            ]) else { urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist)); return }
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(answer.data)
            urlSchemeTask.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }
}

/// Keeps the reader's web view on the book. A tapped link is handed to the reader instead of being followed.
@MainActor
final class BookPaperGate: NSObject, WKNavigationDelegate {
    var tapped: (URL) -> Void = { _ in }
    var loaded: () -> Void = {}

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, url.scheme == BookPaper.scheme, action.targetFrame?.isMainFrame == true else { return .cancel }
        if action.navigationType == .other { return url.host == "part" ? .allow : .cancel }
        if action.navigationType == .linkActivated { tapped(url) }
        return .cancel
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded() }
}
