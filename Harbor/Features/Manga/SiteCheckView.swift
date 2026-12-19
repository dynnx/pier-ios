import SwiftUI
import WebKit

/// One line for each site that wants to see a person first, with the way to its check. Nothing when none does.
struct SiteCheckRows: View {
    /// Only the site this text names, for a screen about one title.
    var message: String? = nil
    let retry: () -> Void
    @State private var open: SiteCheckList.Site?
    private var list: SiteCheckList { .shared }

    var body: some View {
        let sites = list.waiting.filter { message?.contains($0.id) != false }
        if !sites.isEmpty {
            VStack(spacing: 10) {
                ForEach(sites) { site in
                    HStack(spacing: 12) {
                        Text("\(site.source) needs a quick check that you are a person.")
                            .font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Color.inkMuted)
                            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        Button("Do the check") { open = site }
                            .font(Studio.on ? .studio(Studio.metaSize, .semibold) : .footnote.weight(.semibold)).foregroundStyle(Color.ink)
                            .padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle()).buttonStyle(.plain)
                            .accessibilityLabel("Do the check for \(site.source)")
                    }
                }
            }
            .padding(.horizontal, Spacing.page)
            .sheet(item: $open) { site in SiteCheckView(site: site) { open = nil; retry() } }
        }
    }
}

/// The site itself, for as long as its check takes. Pier only watches whether the site lets the reader in.
struct SiteCheckView: View {
    let site: SiteCheckList.Site
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isFinished = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("Do what \(site.id) asks. This closes by itself when the site lets you in.")
                    .font(.footnote).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.page).padding(.vertical, 10)
                SiteCheckWeb(page: site.page, site: site.id, isFinished: isFinished) {
                    SiteCheckList.shared.passed(site.id)
                    done()
                }
            }
            .background(Color.canvas)
            .navigationTitle(site.source).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { isFinished = true } }
            }
        }
    }
}

private struct SiteCheckWeb: UIViewRepresentable {
    let page: URL, site: String
    /// The reader says they are done, for a site Pier can't tell by.
    let isFinished: Bool
    let passed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(site: site, passed: passed) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Away from everything else Pier shows.
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: page))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) { if isFinished { context.coordinator.finish(view) } }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.isDone = true }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let site: String, passed: () -> Void
        var isDone = false
        private var isIn = false, isWatching = false
        init(site: String, passed: @escaping () -> Void) { self.site = site; self.passed = passed }

        /// Only the site and its check: no way out to whatever it advertises.
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let frame = action.targetFrame else { return .cancel }
            guard frame.isMainFrame else { return .allow }
            let host = SiteChecks.name(action.request.url?.host)
            return host == site || host.hasSuffix("." + site) || site.hasSuffix("." + host) ? .allow : .cancel
        }

        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse { isIn = !SiteChecks.isCheck(http) && http.statusCode < 500 }
            return .allow
        }

        func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) {
            guard isIn, !isWatching else { return }
            guard let own = SiteChecks.own[site] else { return finish(view) }
            isWatching = true
            Task { @MainActor [weak self, weak view] in
                while let self, let view, !self.isDone {
                    if await view.configuration.websiteDataStore.httpCookieStore.allCookies().contains(where: { $0.name == own }) { return self.finish(view) }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }

        func finish(_ view: WKWebView) {
            guard !isDone else { return }
            isDone = true
            let site = site
            Task { @MainActor in
                let agent = try? await view.evaluateJavaScript("navigator.userAgent") as? String
                let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies().filter {
                    let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    return SiteChecks.name(domain) == site || domain.hasSuffix("." + site) || site.hasSuffix("." + domain)
                }
                view.stopLoading()
                SiteChecks.shared.keep(cookies, userAgent: agent ?? ForeignWeb.userAgent, for: site)
                #if DEBUG
                print("[Check] \(site) let the reader in, \(cookies.count) cookies")
                #endif
                passed()
            }
        }
    }
}
