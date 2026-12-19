import CoreGraphics
import Foundation
import Libmpv
import SwiftUI

/// Thumbnails for the seek bar.
///
/// A second, silent mpv handle opens the same URL paused, with a tiny cache and software decoding,
/// and renders keyframes through the software render API into ~320 px wide images. Requests are
/// "latest wins": while one seek is in flight only the newest position is remembered. Images are
/// cached per time bucket. The mpv handle is created on the first request and dropped again by
/// `suspend()` (the cache stays) or `invalidate()`.
///
/// Threading: the public API is main-thread only; mpv is only touched on `queue`.
final class SeekPreviewGenerator {
    static let defaultsKey = "seekPreviews"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) == nil || UserDefaults.standard.bool(forKey: defaultsKey)
    }
    /// Set to mirror what the preview instance does to the console (test harness / debugging).
    static var verboseLogging = UserDefaults.standard.bool(forKey: "seekPreviewLog")

    private static let imageWidth = 320
    private static let cacheLimit = 48

    private final class WakeupBox {
        weak var owner: SeekPreviewGenerator?
    }

    let url: URL
    private let options: [(String, String)]
    /// Seconds covered by one cached image.
    let bucketSeconds: Double

    // Main thread
    private var cache: [Int: CGImage] = [:]
    private var order: [Int] = []
    private(set) var failed = false
    private var invalidated = false
    /// A thumbnail for `bucket` is ready (main thread).
    var onImage: ((Int) -> Void)?

    // Queue
    private let queue = DispatchQueue(label: "harbor.mpv.preview", qos: .utility)
    private let box = WakeupBox()
    private var handle: OpaquePointer?
    private var renderer: MPVSoftwareRenderer?
    private var busy: Int?
    private var pending: Int?
    private var done: Set<Int> = []
    private var frameCount = 0
    private var framesAtSeek = 0
    private var restartSeen = false
    private var bufferCurrent = false
    private var seekToken = 0
    private var displaySize = CGSize.zero
    private var buffer: UnsafeMutableRawPointer?
    private var bufferSize = (width: 0, height: 0)
    private let scratch = UnsafeMutableRawPointer.allocate(byteCount: 16 * 16 * 4, alignment: 16)

    init(url: URL, headers: [String: String], duration: Double) {
        self.url = url
        bucketSeconds = min(max(duration / 240, 2), 10)
        var options: [(String, String)] = [
            ("vo", "libmpv"),
            ("ao", "null"),
            ("aid", "no"),
            ("sid", "no"),
            ("pause", "yes"),
            ("hr-seek", "no"),
            ("hwdec", "no"),
            ("vd-lavc-threads", "2"),
            ("vd-lavc-fast", "yes"),
            ("vd-lavc-skiploopfilter", "all"),
            ("sws-fast", "yes"),
            ("sws-scaler", "fast-bilinear"),
            ("video-rotate", "no"),
            ("osd-level", "0"),
            ("input-default-bindings", "no"),
            ("sub-auto", "no"),
            ("audio-file-auto", "no"),
            ("cover-art-auto", "no"),
            ("audio-display", "no"),
            ("load-scripts", "no"),
            ("keep-open", "always"),
            ("idle", "yes"),
            // Network-polite: just enough to hold a keyframe, nothing read ahead, lowest HLS variant.
            // (With the cache on, mpv's `cache-secs` would override the read-ahead limit.)
            ("cache", "no"),
            ("cache-pause", "no"),
            ("demuxer-max-bytes", "8MiB"),
            ("demuxer-max-back-bytes", "0"),
            ("demuxer-readahead-secs", "0"),
            ("demuxer-donate-buffer", "no"),
            ("hls-bitrate", "min"),
            ("network-timeout", "12"),
            // A small TCP window, so a fast server cannot push megabytes nobody will read.
            ("stream-lavf-o", "recv_buffer_size=262144"),
        ]
        options += MPVPlayerEngine.headerOptions(headers)
        self.options = options
    }

    deinit {
        scratch.deallocate()
        buffer?.deallocate()
        if let handle {
            mpv_set_wakeup_callback(handle, nil, nil)
            let renderer = renderer, box = box
            queue.async {
                renderer?.invalidate()
                mpv_terminate_destroy(handle)
                withExtendedLifetime(box) {}
            }
        }
    }

    // MARK: Main-thread API

    func bucket(for seconds: Double) -> Int { Int(max(seconds, 0) / bucketSeconds) }

    /// The image for this position, or the nearest one already made within a few buckets.
    func image(at seconds: Double) -> CGImage? {
        let bucket = bucket(for: seconds)
        if let exact = cache[bucket] { return exact }
        for distance in 1...3 {
            if let near = cache[bucket - distance] ?? cache[bucket + distance] { return near }
        }
        return nil
    }

    /// Asks for the thumbnail at `seconds`. Cheap; call on every drag update.
    func request(_ seconds: Double) {
        guard !failed, !invalidated else { return }
        let bucket = bucket(for: seconds)
        if cache[bucket] != nil {
            touch(bucket)
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.pending = bucket
            self.pump()
        }
    }

    /// Drops the mpv instance and its connection; cached images stay.
    func suspend() {
        queue.async { [weak self] in self?.destroyHandle() }
    }

    /// Stops for good.
    func invalidate() {
        invalidated = true
        onImage = nil
        cache.removeAll()
        order.removeAll()
        suspend()
    }

    private func touch(_ bucket: Int) {
        if let index = order.firstIndex(of: bucket) { order.remove(at: index) }
        order.append(bucket)
    }

    private func store(_ image: CGImage, bucket: Int) {
        guard !invalidated else { return }
        cache[bucket] = image
        touch(bucket)
        var evicted: [Int] = []
        while order.count > Self.cacheLimit {
            let old = order.removeFirst()
            cache[old] = nil
            evicted.append(old)
        }
        if !evicted.isEmpty {
            queue.async { [weak self] in self?.done.subtract(evicted) }
        }
        onImage?(bucket)
    }

    // MARK: Queue

    private func log(_ text: @autoclosure () -> String) {
        if Self.verboseLogging { NSLog("[preview] %@", text()) }
    }

    private func pump() {
        guard busy == nil, let bucket = pending else { return }
        pending = nil
        if done.contains(bucket) { return }
        let target = Double(bucket) * bucketSeconds
        if handle == nil {
            guard createHandle(start: target) else {
                fail("could not create mpv")
                return
            }
        } else {
            command(["seek", String(format: "%.3f", target), "absolute+keyframes"])
        }
        busy = bucket
        framesAtSeek = frameCount
        restartSeen = false
        bufferCurrent = false
        seekToken += 1
        let token = seekToken
        // A seek that never produces a frame (dead connection, broken index) must not block the rest.
        queue.asyncAfter(deadline: .now() + (frameCount == 0 ? 20 : 6)) { [weak self] in
            guard let self, self.seekToken == token, self.busy == bucket else { return }
            self.log("bucket \(bucket) timed out")
            self.busy = nil
            self.pump()
        }
    }

    private func createHandle(start: Double) -> Bool {
        guard let mpv = mpv_create() else { return false }
        mpv_request_log_messages(mpv, Self.verboseLogging ? "v" : "no")
        for (name, value) in options {
            let status = mpv_set_option_string(mpv, name, value)
            if status < 0 { log("option \(name)=\(value) rejected: \(String(cString: mpv_error_string(status)))") }
        }
        guard mpv_initialize(mpv) >= 0 else {
            mpv_terminate_destroy(mpv)
            return false
        }
        guard let renderer = MPVSoftwareRenderer(handle: mpv, queue: queue) else {
            mpv_terminate_destroy(mpv)
            return false
        }
        renderer.onFrame = { [weak self] in self?.frameArrived() }
        self.renderer = renderer
        handle = mpv
        frameCount = 0
        displaySize = .zero
        mpv_observe_property(mpv, 1, "dwidth", MPV_FORMAT_INT64)
        mpv_observe_property(mpv, 2, "dheight", MPV_FORMAT_INT64)
        box.owner = self
        mpv_set_wakeup_callback(mpv, { context in
            guard let context else { return }
            let box = Unmanaged<WakeupBox>.fromOpaque(context).takeUnretainedValue()
            guard let owner = box.owner else { return }
            owner.queue.async { owner.drain() }
        }, Unmanaged.passUnretained(box).toOpaque())

        var args = ["loadfile", url.absoluteString, "replace"]
        if start > 1 {
            if mpv_client_api_version() >= (2 << 16 | 3) { args.append("-1") }
            args.append(String(format: "start=%.3f", start))
        }
        command(args)
        log("opened \(url.host ?? url.lastPathComponent)")
        return true
    }

    private func destroyHandle() {
        guard let handle else { return }
        self.handle = nil
        box.owner = nil
        mpv_set_wakeup_callback(handle, nil, nil)
        renderer?.invalidate()
        renderer = nil
        mpv_terminate_destroy(handle)
        busy = nil
        pending = nil
        seekToken += 1
        log("closed")
    }

    private func fail(_ reason: String) {
        log("failed: \(reason)")
        destroyHandle()
        DispatchQueue.main.async { [weak self] in self?.failed = true }
    }

    private func command(_ args: [String]) {
        guard let handle else { return }
        var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
        cargs.append(nil)
        mpv_command_async(handle, 0, &cargs)
        for pointer in cargs { free(UnsafeMutablePointer(mutating: pointer)) }
    }

    private func drain() {
        while let handle, let event = mpv_wait_event(handle, 0) {
            switch event.pointee.event_id {
            case MPV_EVENT_NONE:
                return
            case MPV_EVENT_PLAYBACK_RESTART:
                restartSeen = true
                finishIfReady()
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let data = event.pointee.data else { continue }
                let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
                guard property.format == MPV_FORMAT_INT64, let value = property.data else { continue }
                let number = CGFloat(value.assumingMemoryBound(to: Int64.self).pointee)
                if event.pointee.reply_userdata == 1 { displaySize.width = number } else { displaySize.height = number }
                finishIfReady()
            case MPV_EVENT_END_FILE:
                guard let data = event.pointee.data else { continue }
                let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if end.reason == MPV_END_FILE_REASON_ERROR {
                    fail(String(cString: mpv_error_string(end.error)))
                    return
                }
            case MPV_EVENT_LOG_MESSAGE:
                guard Self.verboseLogging, let data = event.pointee.data else { continue }
                let message = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                NSLog("[preview-mpv] [%@] %@", String(cString: message.prefix),
                      String(cString: message.text).trimmingCharacters(in: .whitespacesAndNewlines))
            default:
                break
            }
        }
    }

    /// Target pixel size once the picture's display size is known.
    private var targetSize: (width: Int, height: Int)? {
        guard displaySize.width > 0, displaySize.height > 0 else { return nil }
        let width = Self.imageWidth
        let height = Int((CGFloat(width) * displaySize.height / displaySize.width).rounded())
        return (width, min(max(height & ~1, 90), 480))
    }

    private func prepareBuffer() -> Bool {
        guard let size = targetSize else { return false }
        if buffer == nil || bufferSize != size {
            buffer?.deallocate()
            buffer = UnsafeMutableRawPointer.allocate(byteCount: size.width * size.height * 4, alignment: 16)
            bufferSize = size
        }
        return true
    }

    /// mpv has a new frame: it has to be drawn right away, or mpv's video thread stalls waiting.
    private func frameArrived() {
        guard let renderer else { return }
        frameCount += 1
        if prepareBuffer(), let buffer {
            bufferCurrent = renderer.draw(into: buffer, width: bufferSize.width, height: bufferSize.height,
                                          stride: bufferSize.width * 4)
        } else {
            renderer.draw(into: scratch, width: 16, height: 16, stride: 64)
            bufferCurrent = false
        }
        finishIfReady()
    }

    private func finishIfReady() {
        guard let bucket = busy, restartSeen, frameCount > framesAtSeek, let renderer, prepareBuffer(),
              let buffer else { return }
        if !bufferCurrent {
            // The frame came before its size was known; mpv redraws the same frame on request.
            guard renderer.draw(into: buffer, width: bufferSize.width, height: bufferSize.height,
                                stride: bufferSize.width * 4) else { return }
        }
        bufferCurrent = false
        busy = nil
        done.insert(bucket)
        if let image = Self.makeImage(buffer, width: bufferSize.width, height: bufferSize.height) {
            log("bucket \(bucket) ready")
            DispatchQueue.main.async { [weak self] in self?.store(image, bucket: bucket) }
        }
        pump()
    }

    private static func makeImage(_ buffer: UnsafeMutableRawPointer, width: Int, height: Int) -> CGImage? {
        let data = Data(bytes: buffer, count: width * height * 4)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - View model glue

extension PlayerViewModel {
    /// Thumbnails need a seekable, finite stream, and the user's permission.
    private var seekPreviewAllowed: Bool {
        SeekPreviewGenerator.isEnabled && canSeek && !isLive && duration > 30 && !inBackground
            && !TorrentEngine.shared.owns(currentURL)     // a second reader would jump about in the torrent
    }

    /// Call when a scrub starts or moves. Creates the generator on first use.
    func updateSeekPreview() {
        guard isScrubbing, seekPreviewAllowed else {
            if scrubPreview != nil { scrubPreview = nil }
            return
        }
        if seekPreview?.url != currentURL {
            seekPreview?.invalidate()
            let generator = SeekPreviewGenerator(url: currentURL, headers: currentHeaders, duration: duration)
            generator.onImage = { [weak self] _ in
                guard let self, self.isScrubbing else { return }
                self.scrubPreview = self.seekPreview?.image(at: self.scrubPosition)
            }
            seekPreview = generator
        }
        guard let seekPreview else { return }
        seekPreview.request(scrubPosition)
        let image = seekPreview.image(at: scrubPosition)
        if image !== scrubPreview { scrubPreview = image }
        seekPreviewIdleTask?.cancel()
    }

    /// The scrub ended: hide the thumbnail and let go of the connection after a quiet spell.
    func endSeekPreview() {
        scrubPreview = nil
        seekPreviewIdleTask?.cancel()
        guard seekPreview != nil else { return }
        seekPreviewIdleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard !Task.isCancelled, let self, !self.isScrubbing else { return }
            self.seekPreview?.suspend()
        }
    }

    /// The stream changed or the player is closing.
    func discardSeekPreview() {
        seekPreviewIdleTask?.cancel()
        seekPreview?.invalidate()
        seekPreview = nil
        scrubPreview = nil
    }
}

// MARK: - Views

/// The thumbnail above the seek bar's time bubble.
struct SeekPreviewThumbnail: View {
    let image: CGImage
    var width: CGFloat = 168

    var body: some View {
        let aspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.medium)
            .frame(width: width, height: (width / aspect).rounded())
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// Settings row for the seek-bar thumbnails. Stored in UserDefaults under "seekPreviews" (default on).
struct SeekPreviewSettingRow: View {
    @AppStorage(SeekPreviewGenerator.defaultsKey) private var enabled = true

    var body: some View {
        SettingToggle(title: "Seek previews",
                      detail: "Shows a thumbnail of the picture while you drag the seek bar. Opens a second, small connection to the stream.",
                      isOn: $enabled)
    }
}
