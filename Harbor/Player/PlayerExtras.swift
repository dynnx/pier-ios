import AVKit
import SwiftUI
import UIKit

/// Second subtitle track, A/B loop, frame grab, stall recovery and the system-player handoff.
extension PlayerViewModel {
    // MARK: Second subtitle

    /// Shows another subtitle track at the top of the picture. `nil` turns it off.
    func selectSecondarySubtitle(_ track: PlayerTrack?) {
        secondarySubtitleID = track?.id
        engine?.set("secondary-sid", track.map { String($0.id) } ?? "no")
        Haptics.select()
    }

    /// Picks the configured second subtitle language once tracks are known.
    func applySecondarySubtitleDefault() {
        guard !didApplySecondaryDefault, !subtitleTracks.isEmpty else { return }
        didApplySecondaryDefault = true
        let wanted = Self.languageCodes(settings.secondSubtitleLanguage)
        guard !wanted.isEmpty,
              let track = subtitleTracks.first(where: { t in
                  !t.isSelected && wanted.contains((t.lang ?? "").lowercased())
              }) else { return }
        secondarySubtitleID = track.id
        engine?.set("secondary-sid", String(track.id))
    }

    // MARK: A/B loop

    var abLoopLabel: String {
        switch (abLoopA, abLoopB) {
        case (nil, _): "Set start"
        case (.some, nil): "Set end"
        default: "Clear loop"
        }
    }

    /// First press marks the start, second the end, third clears the loop.
    func cycleABLoop() {
        Haptics.select()
        if abLoopA == nil {
            abLoopA = position
            engine?.set("ab-loop-a", position)
            showToast("Loop start set")
        } else if abLoopB == nil {
            guard position > (abLoopA ?? 0) + 0.5 else { showToast("Move forward to set the end"); return }
            abLoopB = position
            engine?.set("ab-loop-b", position)
            showToast("Looping this part")
        } else {
            clearABLoop()
            showToast("Loop cleared")
        }
    }

    func clearABLoop() {
        abLoopA = nil; abLoopB = nil
        engine?.set("ab-loop-a", "no")
        engine?.set("ab-loop-b", "no")
    }

    // MARK: Frame grab

    /// Saves the current video frame (without subtitles) to the photo library.
    func grabFrame() {
        guard let engine else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("harbor-frame-\(Int(Date().timeIntervalSince1970)).jpg")
        engine.command(["screenshot-to-file", file.path, "video"])
        Haptics.tap()
        Task { [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(250))
                if let image = UIImage(contentsOfFile: file.path) {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    try? FileManager.default.removeItem(at: file)
                    self?.showToast("Frame saved to Photos")
                    return
                }
            }
            self?.showToast("Couldn't capture this frame")
        }
    }

    // MARK: Stall recovery

    private var nextUntriedSource: PlaybackSource? {
        guard settings.autoNextOnStall, !isLive, triedSourceIDs.count < 4 else { return nil }
        return sources.first { $0.id != currentSourceID && !triedSourceIDs.contains($0.id) }
    }

    /// Called whenever buffering starts or stops. A stream stuck buffering for the configured
    /// time is swapped for the next ranked source at the same position.
    func bufferingChanged() {
        stallTask?.cancel()
        if isLive {
            watchLiveStall()
            return
        }
        guard isBuffering, isReady, !isPaused, nextUntriedSource != nil else { return }
        let wait = max(5, settings.stallSeconds)
        stallTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled, !self.closed, self.isBuffering, !self.isPaused else { return }
            self.advanceToNextSource(reason: "This source stalled. Trying the next one.")
        }
    }

    /// A live stream can freeze without ever reporting an error; opening it again is what brings it back.
    private func watchLiveStall() {
        guard isBuffering, isReady, !isPaused else { return }
        stallTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self, !Task.isCancelled, !self.closed, self.isBuffering, self.isReady, !self.isPaused else { return }
            self.reconnectLive(reason: "The channel stopped sending video.")
        }
    }

    /// Returns true when another source was started in place of the failed one.
    @discardableResult
    func advanceToNextSource(reason: String) -> Bool {
        guard let next = nextUntriedSource else { return false }
        if let current = currentSourceID { triedSourceIDs.insert(current) }
        triedSourceIDs.insert(next.id)
        showToast(reason)
        pendingSwitch = nil
        switchingSourceID = nil
        switchSource(next, byHand: false)
        return true
    }

    // MARK: System player (AirPlay video and picture in picture)

    /// The system player handles MP4/MOV and HLS only; everything else stays in Harbor's player.
    var canOpenInSystemPlayer: Bool {
        // Nor can it bring a sound file along.
        if request.sounds[currentURL] != nil { return false }
        guard let scheme = currentURL.scheme?.lowercased(), scheme == "http" || scheme == "https" || currentURL.isFileURL else {
            return currentURL.isFileURL && ["mp4", "m4v", "mov"].contains(currentURL.pathExtension.lowercased())
        }
        let ext = currentURL.pathExtension.lowercased()
        return ["mp4", "m4v", "mov", "m3u8"].contains(ext) || currentURL.absoluteString.lowercased().contains(".m3u8")
    }

    /// Why AirPlay video (the system player) can't take what plays now; nil when it can.
    var airPlayVideoProblem: String? {
        if canOpenInSystemPlayer { return nil }
        if request.sounds[currentURL] != nil {
            return "This stream plays with a separate sound file, which AirPlay can't bring along. Use another Pier or Chromecast, or AirPlay only the sound."
        }
        let ext = currentURL.pathExtension.uppercased()
        return "AirPlay video takes MP4 and HLS streams\(ext.isEmpty ? "" : ", and this one is \(ext)"). Use another Pier (an Apple TV with Pier plays everything), Chromecast or a DLNA TV, or pick an MP4 source."
    }

    /// `showingAirPlay` opens the AirPlay list right away, for "AirPlay video" in the cast menu.
    func openInSystemPlayer(showingAirPlay: Bool = false) {
        guard canOpenInSystemPlayer, let presenter = Self.topViewController() else { return }
        pause()
        panel = nil
        var options: [String: Any] = [:]
        if !currentHeaders.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = currentHeaders }
        let item = AVPlayerItem(asset: AVURLAsset(url: currentURL, options: options))
        let player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = true
        if !isLive, position > 1 {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        }
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        SystemPlayerReturn.follow(controller) { [weak self] seconds in
            guard let self, !self.isLive else { return }
            self.seek(to: seconds)
        }
        presenter.present(controller, animated: true) {
            player.play()
            if showingAirPlay { Self.showAirPlayList(in: controller.view) }
        }
    }

    /// Opens the system AirPlay list as if its button were pressed. The hidden picker stays with the player, which owns it.
    private static func showAirPlayList(in host: UIView) {
        let picker = AVRoutePickerView(frame: CGRect(x: host.bounds.midX, y: host.bounds.midY, width: 1, height: 1))
        picker.prioritizesVideoDevices = true
        picker.alpha = 0.01
        host.addSubview(picker)
        picker.layoutIfNeeded()
        (picker.subviews.first { $0 is UIButton } as? UIButton)?.sendActions(for: .touchUpInside)
    }

    static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

/// Hands the place reached in the system player back to Pier's own, so a film watched on the TV goes on from there.
@MainActor
private final class SystemPlayerReturn: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
    /// The controller keeps its delegate weakly. There is one system player at a time.
    private static var current: SystemPlayerReturn?

    private let back: (Double) -> Void
    private var inPictureInPicture = false

    private init(back: @escaping (Double) -> Void) {
        self.back = back
    }

    static func follow(_ controller: AVPlayerViewController, back: @escaping (Double) -> Void) {
        let follower = SystemPlayerReturn(back: back)
        current = follower
        controller.delegate = follower
    }

    func playerViewController(_ controller: AVPlayerViewController, willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            // A swipe down that was let go again leaves the player open.
            guard let self, !context.isCancelled, !self.inPictureInPicture else { return }
            self.finish(controller)
        }
    }

    func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
        inPictureInPicture = true
    }

    func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
        inPictureInPicture = false
        if controller.presentingViewController == nil { finish(controller) }
    }

    private func finish(_ controller: AVPlayerViewController) {
        controller.player?.pause()
        if let seconds = controller.player?.currentTime().seconds, seconds.isFinite, seconds > 1 { back(seconds) }
        if Self.current === self { Self.current = nil }
    }
}

/// The system AirPlay button. Audio follows the chosen route for any stream.
struct AirPlayRouteButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(Color.accent)
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
