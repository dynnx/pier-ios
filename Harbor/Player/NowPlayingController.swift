import AVFoundation
import MediaPlayer
import UIKit

/// Audio session, lock-screen / Control Centre metadata and remote commands for the player.
@MainActor
final class NowPlayingController {
    struct Handlers {
        var play: () -> Void
        var pause: () -> Void
        var toggle: () -> Void
        var skip: (Double) -> Void
        var seek: (Double) -> Void
        var next: (() -> Void)?
        var interruptionBegan: () -> Void
        var interruptionEnded: (_ shouldResume: Bool) -> Void
        var outputLost: () -> Void
        /// Another player took over the lock screen.
        var replaced: (() -> Void)? = nil
    }

    private var handlers: Handlers?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var observers: [NSObjectProtocol] = []
    private var info: [String: Any] = [:]
    private var artworkTask: Task<Void, Never>?
    private var active = false

    /// The player that has the lock screen now.
    private static weak var holder: NowPlayingController?

    func activate(handlers: Handlers, seekStep: Int, seekBackStep: Int, isLive: Bool) {
        if let other = Self.holder, other !== self { other.handlers?.replaced?() }
        Self.holder = self
        self.handlers = handlers
        active = true
        let session = AVAudioSession.sharedInstance()
        Self.sessionLock.lock()
        Self.sessionUsers += 1
        Self.sessionLock.unlock()
        // Session calls can block for a while, so they stay off the main thread (in order).
        Self.sessionQueue.async {
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        }
        installCommands(seekStep: seekStep, seekBackStep: seekBackStep, isLive: isLive)

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session,
                                            queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                switch type {
                case .began: self.handlers?.interruptionBegan()
                case .ended:
                    Self.sessionQueue.async { try? AVAudioSession.sharedInstance().setActive(true) }
                    self.handlers?.interruptionEnded(options.contains(.shouldResume))
                default: break
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session,
                                            queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated {
                // Headphones unplugged / Bluetooth gone: never blast the speaker.
                if reason == .oldDeviceUnavailable, let self, self.active { self.handlers?.outputLost() }
            }
        })
    }

    /// Removes commands and metadata. The audio session itself is released by `releaseAudioSession()`
    /// once mpv's audio output is gone.
    func deactivate() {
        guard active else { return }
        active = false
        handlers = nil
        artworkTask?.cancel()
        for (command, target) in commandTargets { command.removeTarget(target) }
        commandTargets.removeAll()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        info.removeAll()
        // What a newer player shows there stays.
        guard Self.holder == nil || Self.holder === self else { return }
        Self.holder = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    nonisolated static let sessionQueue = DispatchQueue(label: "harbor.player.audio-session")
    nonisolated private static let sessionLock = NSLock()
    nonisolated(unsafe) private static var sessionUsers = 0

    /// Call once per `activate`, after mpv's audio output is gone. The session is only given up
    /// when no newer player has claimed it in the meantime.
    nonisolated static func releaseAudioSession() {
        sessionLock.lock()
        sessionUsers = max(sessionUsers - 1, 0)
        sessionLock.unlock()
        sessionQueue.async {
            sessionLock.lock()
            let idle = sessionUsers == 0
            sessionLock.unlock()
            if idle {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func installCommands(seekStep: Int, seekBackStep: Int, isLive: Bool) {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, enabled: Bool = true,
                 _ action: @escaping (MPRemoteCommandEvent) -> Void) {
            command.isEnabled = enabled
            let target = command.addTarget { [weak self] event in
                guard self?.active == true else { return .commandFailed }
                action(event)
                return .success
            }
            commandTargets.append((command, target))
        }
        add(center.playCommand) { [weak self] _ in self?.handlers?.play() }
        add(center.pauseCommand) { [weak self] _ in self?.handlers?.pause() }
        add(center.togglePlayPauseCommand) { [weak self] _ in self?.handlers?.toggle() }
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: seekStep)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: seekBackStep)]
        add(center.skipForwardCommand, enabled: !isLive) { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? Double(seekStep)
            self?.handlers?.skip(interval)
        }
        add(center.skipBackwardCommand, enabled: !isLive) { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? Double(seekBackStep)
            self?.handlers?.skip(-interval)
        }
        add(center.changePlaybackPositionCommand, enabled: !isLive) { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return }
            self?.handlers?.seek(event.positionTime)
        }
        add(center.nextTrackCommand, enabled: handlers?.next != nil) { [weak self] _ in self?.handlers?.next?() }
    }

    func setNextAvailable(_ available: Bool) {
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = available
    }

    func setMetadata(title: String, subtitle: String?, artwork: URL?, isLive: Bool) {
        info[MPMediaItemPropertyTitle] = title
        info[MPMediaItemPropertyArtist] = subtitle
        info[MPNowPlayingInfoPropertyIsLiveStream] = isLive
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        info[MPMediaItemPropertyArtwork] = nil
        info[MPMediaItemPropertyPlaybackDuration] = nil
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = nil
        publish()
        artworkTask?.cancel()
        guard let artwork else { return }
        artworkTask = Task { [weak self] in
            guard let data = try? await HTTP.data(artwork, timeout: 15), !Task.isCancelled,
                  let image = UIImage(data: data) else { return }
            guard let self, self.active else { return }
            self.info[MPMediaItemPropertyArtwork] = Self.makeArtwork(image)
            self.publish()
        }
    }

    /// For sound only: says so, and takes a cover that is already here.
    func setAudio(cover: UIImage?, chapter: String?) {
        guard active else { return }
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        info[MPMediaItemPropertyAlbumTitle] = chapter
        if let cover { info[MPMediaItemPropertyArtwork] = Self.makeArtwork(cover) }
        publish()
    }

    /// Built outside the main actor: MediaPlayer calls the image handler on its own queue.
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    func update(position: Double, duration: Double, rate: Double, paused: Bool) {
        guard active else { return }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = paused ? 0.0 : rate
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        publish()
        MPNowPlayingInfoCenter.default().playbackState = paused ? .paused : .playing
    }

    private func publish() {
        guard active else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
