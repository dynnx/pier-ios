import SwiftUI
import ImageIO
import UIKit

/// Image pipeline for manga covers and pages. Separate from `ImagePipeline` because these requests carry
/// headers (the Suwayomi server's basic auth, desktop's reader User-Agent) and pages are downsampled by
/// width, not by longest edge, so tall webtoon strips stay sharp.
final class MangaImageLoader: @unchecked Sendable {
    static let shared = MangaImageLoader()

    /// Desktop's IMAGE_FALLBACK_HEADERS (image-request-headers.ts).
    private static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"

    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    private var authByBase: [String: String] = [:]
    /// Headers an extension asks for (usually a Referer), by address, and by host for covers, which outlive the search
    /// that found them.
    private var headersByURL: [String: [String: String]] = [:]
    private var headersByHost: [String: [String: String]] =
        UserDefaults.standard.dictionary(forKey: "manga.imageHeaders") as? [String: [String: String]] ?? [:]
    /// What has to be done to some pages once they are here, by address.
    private var finishByURL: [String: @Sendable (Data) async throws -> Data] = [:]
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 600 << 20, diskPath: "harbor-manga")
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.timeoutIntervalForRequest = 30
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c)
    }()

    private init() { cache.totalCostLimit = 160 << 20 }

    func setAuth(_ map: [String: String]) {
        lock.lock(); authByBase = map; lock.unlock()
    }

    func setHeaders(_ headers: [String: String], for urls: [String], keepForHost: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        if headersByURL.count > 4000 { headersByURL = [:] }
        for u in urls {
            headersByURL[u] = headers
            if keepForHost, let host = URL(string: u)?.host, headersByHost[host] != headers {
                headersByHost[host] = headers
                UserDefaults.standard.set(headersByHost, forKey: "manga.imageHeaders")
            }
        }
    }

    func setFinish(for url: String, _ finish: @escaping @Sendable (Data) async throws -> Data) {
        lock.withLock {
            if finishByURL.count > 4000 { finishByURL = [:] }
            finishByURL[url] = finish
        }
    }
    private func finished(_ data: Data, _ url: URL) async -> Data? {
        guard let finish = lock.withLock({ finishByURL[url.absoluteString] }) else { return data }
        return try? await finish(data)
    }

    /// Call with the lock held.
    private func requestUnlocked(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        // MangaDex wants the app's own name; other image hosts get desktop's browser one.
        req.setValue(MangaDexClient.isPage(url) ? TrackerHTTP.userAgent : Self.userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in headersByURL[url.absoluteString] ?? url.host.flatMap({ headersByHost[$0] }) ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
        if let a = authByBaseUnlocked(url.absoluteString) { req.setValue(a, forHTTPHeaderField: "Authorization") }
        if let ticket = SiteChecks.shared.ticket(for: url) { ForeignWeb.show(ticket, on: &req, keptBy: nil) }
        return req
    }

    private func key(_ url: URL, _ width: Int, _ crop: Bool) -> String { "\(url.absoluteString)#\(width)\(crop ? "c" : "")" }

    func cached(_ url: URL, widthPx: Int, crop: Bool = false) -> UIImage? { cache.object(forKey: key(url, widthPx, crop) as NSString) }

    /// Loads and decodes off the main thread. `widthPx` is the widest the image will be drawn, in pixels.
    /// `crop` cuts the blank border off a page.
    func image(_ url: URL, widthPx: Int, crop: Bool = false) async -> UIImage? {
        let k = key(url, widthPx, crop)
        if let hit = cache.object(forKey: k as NSString) { return hit }
        let task: Task<UIImage?, Never> = {
            lock.lock(); defer { lock.unlock() }
            if let t = inflight[k] { return t }
            let req = requestUnlocked(url)
            let t = Task<UIImage?, Never>.detached(priority: .userInitiated) { [session, cache] in
                // A picture from the person's own Komga, Kavita or OPDS server: the server's client signs in for it.
                if url.scheme == OwnServerImage.scheme {
                    guard let data = await OwnServerFileHub.shared.data(url), let whole = Self.decode(data, widthPx: widthPx) else { return nil }
                    let img = crop ? Self.cropped(whole) : whole
                    cache.setObject(img, forKey: k as NSString, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
                    return img
                }
                let began = Date()
                let answer = try? await session.data(for: req)
                let http = answer?.1 as? HTTPURLResponse
                let ok = answer != nil && (http.map { (200..<300).contains($0.statusCode) } ?? true)
                var data: Data?
                if ok, let answer { data = await self.finished(answer.0, url) }
                let whole = data.flatMap { Self.decode($0, widthPx: widthPx) }
                let img = crop ? whole.map(Self.cropped) : whole
                MangaDexClient.reportImage(url, ok: img != nil, bytes: answer?.0.count ?? 0, ms: Int(Date().timeIntervalSince(began) * 1000),
                                           cached: http?.value(forHTTPHeaderField: "X-Cache")?.hasPrefix("HIT") ?? false)
                guard let img else { return nil }
                cache.setObject(img, forKey: k as NSString, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
                return img
            }
            inflight[k] = t
            return t
        }()
        let result = await task.value
        finish(k)
        return result
    }

    private func finish(_ k: String) {
        lock.lock(); inflight[k] = nil; lock.unlock()
    }

    /// auth-registry.ts `suwayomiAuthFor`: the header of the longest server base the URL sits under.
    /// Call with the lock held.
    private func authByBaseUnlocked(_ url: String) -> String? {
        var best: String?
        var bestLen = -1
        for (base, header) in authByBase where (url.hasPrefix(base + "/") || url == base) && base.count > bestLen {
            best = header
            bestLen = base.count
        }
        return best
    }

    /// Warms the cache for pages about to be shown.
    func prefetch(_ urls: [URL], widthPx: Int, crop: Bool = false) {
        for u in urls where cached(u, widthPx: widthPx, crop: crop) == nil {
            Task.detached(priority: .utility) { _ = await self.image(u, widthPx: widthPx, crop: crop) }
        }
    }

    /// The raw file of a page, for offline copies. Shares the session's disk cache with the reader.
    func file(_ url: URL) async -> Data? {
        if url.scheme == OwnServerImage.scheme {
            return await OwnServerFileHub.shared.data(url).flatMap { d in CGImageSourceCreateWithData(d as CFData, nil).map({ CGImageSourceGetCount($0) > 0 }) == true ? d : nil }
        }
        let req = lock.withLock { requestUnlocked(url) }
        guard let (raw, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true, let data = await finished(raw, url),
              CGImageSourceCreateWithData(data as CFData, nil).map({ CGImageSourceGetCount($0) > 0 }) == true else { return nil }
        return data
    }

    private static func decode(_ data: Data, widthPx: Int) -> UIImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { return UIImage(data: data) }
        var maxPixel = widthPx
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 {
            let scale = min(1, Double(widthPx) / w)
            // Thumbnail size is the longest edge; cap it so one very tall strip cannot take all the memory.
            maxPixel = Int(min(12_000, max(w, h) * scale))
        }
        let thumb = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                     kCGImageSourceShouldCacheImmediately: true,
                     kCGImageSourceCreateThumbnailWithTransform: true,
                     kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel)] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumb) else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }
}

extension MangaImageLoader {
    /// The page without its blank border: rows and columns from each edge that are all the corner's colour, up to a fifth.
    static func cropped(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage, cg.width > 100, cg.height > 100 else { return image }
        let w = 160, h = min(1200, max(1, cg.height * w / cg.width))
        var px = [UInt8](repeating: 0, count: w * h)
        let drawn = px.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return image }
        let blank = Int(px[0])
        // Only paper-white and black borders: anything else is art.
        guard blank > 225 || blank < 30 else { return image }
        func isBlank(_ i: Int) -> Bool { abs(Int(px[i]) - blank) < 22 }
        func row(_ y: Int) -> Bool { (0..<w).allSatisfy { isBlank(y * w + $0) } }
        func column(_ x: Int) -> Bool { (0..<h).allSatisfy { isBlank($0 * w + x) } }
        var top = 0, bottom = 0, left = 0, right = 0
        while top < h / 5, row(top) { top += 1 }
        while bottom < h / 5, row(h - 1 - bottom) { bottom += 1 }
        while left < w / 5, column(left) { left += 1 }
        while right < w / 5, column(w - 1 - right) { right += 1 }
        guard top + bottom + left + right > 4 else { return image }
        let sx = CGFloat(cg.width) / CGFloat(w), sy = CGFloat(cg.height) / CGFloat(h)
        // A hair of the border stays, so nothing touches the edge.
        func keep(_ n: Int) -> CGFloat { CGFloat(max(0, n - 1)) }
        let rect = CGRect(x: keep(left) * sx, y: keep(top) * sy, width: CGFloat(cg.width) - (keep(left) + keep(right)) * sx,
                          height: CGFloat(cg.height) - (keep(top) + keep(bottom)) * sy).integral
        return cg.cropping(to: rect).map { UIImage(cgImage: $0) } ?? image
    }
}

/// Cover artwork through the manga pipeline; fills its frame.
struct MangaCover: View {
    let url: String?
    var title: String = ""
    var radius: CGFloat = Radius.lg

    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        // An overlay never changes the size of what is under it, so covers of any shape keep the card's own.
        LinearGradient(colors: Studio.on ? [.surface, .surface] : [.elevated, .surface], startPoint: .top, endPoint: .bottom)
        .overlay {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
            } else {
                Text(title)
                    .font(.display(13, weight: .medium))
                    .foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Studio.on ? Color.clear : Color.hairline, lineWidth: 1))
        .task(id: url) {
            guard let u = url.flatMap(URL.init(string:)) else { image = nil; return }
            let px = Int(220 * min(scale, 3))
            if let hit = MangaImageLoader.shared.cached(u, widthPx: px) { image = hit; return }
            let loaded = await MangaImageLoader.shared.image(u, widthPx: px)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}
