import AVFoundation
import Foundation
import Speech

/// What you say back to the film: Subling's shadowing and the spoken answers of its dictation. The page
/// (SublingSpeakScript) asks for one step at a time and the app answers when that step is done:
///
///   mic          asks for the microphone once and starts a take
///   take {ms, quiet}  waits for the end of the take: after `ms`, or when you stop talking (`quiet`)
///   enough       ends the take now
///   words {lang} the words in the take
///   mine         plays the take
///   quiet        stops playing it
///   hush         stops everything and throws the take away
///
/// A take is a file on this device until the next one starts.
@MainActor
final class SublingVoice {
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var enough = false
    private var round = 0
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("subling-take.m4a")

    #if DEBUG
    /// `-sublingTake <file>`: stands in for the microphone, which the simulator has no use for.
    private var fake: URL? { UserDefaults.standard.string(forKey: "sublingTake").map { URL(fileURLWithPath: $0) } }
    #else
    private var fake: URL? { nil }
    #endif
    private var take: URL { fake ?? file }

    func handle(_ m: [String: Any]) async -> Any? {
        switch m["do"] as? String ?? "" {
        case "mic": return await start()
        case "take":
            await finish(after: (m["ms"] as? NSNumber)?.doubleValue ?? 8000, quiet: m["quiet"] as? Bool ?? false)
            return true
        case "enough":
            enough = true
            return true
        case "words":
            let mine = round
            let answer: [String: Any]
            do { answer = ["text": try await Self.words(in: take, language: m["lang"] as? String ?? "")] }
            catch { answer = ["error": error.localizedDescription] }
            return mine == round ? answer : nil
        case "mine":
            await play()
            return true
        case "quiet":
            player?.stop()
            return true
        case "hush":
            hush()
            return true
        default: return nil
        }
    }

    func hush() {
        round += 1
        enough = true
        player?.stop()
        player = nil
        if recorder != nil {
            stopRecorder()
            Task { await giveBack() }
        }
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: Recording

    private func start() async -> [String: Any] {
        hush()
        enough = false
        let mine = round
        if fake != nil { return ["ok": true] }
        guard await AVAudioApplication.requestRecordPermission() else {
            return ["error": "Allow the microphone for Pier in the Settings app.", "denied": true]
        }
        guard mine == round else { return ["error": ""] }
        let ready = await Self.session { session in
            // Headphones keep their good sound: the phone's own microphone listens.
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        }
        guard mine == round else { return ["error": ""] }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
                                       AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        guard ready, let recorder = try? AVAudioRecorder(url: file, settings: settings) else {
            await giveBack()
            return ["error": "The microphone could not start."]
        }
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            await giveBack()
            return ["error": "The microphone could not start."]
        }
        self.recorder = recorder
        return ["ok": true]
    }

    private func finish(after ms: Double, quiet: Bool) async {
        let mine = round, began = Date()
        let limit = min(max(ms, 500), 20000) / 1000
        var listener = TakeEnd()
        while mine == round, !enough, Date().timeIntervalSince(began) < limit {
            try? await Task.sleep(for: .milliseconds(80))
            if fake != nil { if quiet { break } else { continue } }
            guard let recorder else { break }
            recorder.updateMeters()
            if quiet, listener.isOver(level: Double(recorder.averagePower(forChannel: 0)), at: Date().timeIntervalSince(began)) { break }
        }
        guard mine == round else { return }
        stopRecorder()
        await giveBack()
    }

    private func stopRecorder() {
        guard let recorder else { return }
        recorder.stop()
        self.recorder = nil
    }

    /// The film's sound goes on as before.
    private func giveBack() async {
        guard fake == nil else { return }
        _ = await Self.session { try $0.setCategory(.playback, mode: .moviePlayback); try $0.setActive(true) }
    }

    /// Changing the audio session can take a moment, so not on the main thread.
    private nonisolated static func session(_ change: @escaping @Sendable (AVAudioSession) throws -> Void) async -> Bool {
        await withCheckedContinuation { go in
            NowPlayingController.sessionQueue.async {
                do { try change(AVAudioSession.sharedInstance()); go.resume(returning: true) } catch { go.resume(returning: false) }
            }
        }
    }

    // MARK: Playing

    private func play() async {
        let mine = round
        player?.stop()
        guard let player = try? AVAudioPlayer(contentsOf: take) else { return }
        self.player = player
        guard player.play() else { return }
        while mine == round, self.player === player, player.isPlaying { try? await Task.sleep(for: .milliseconds(60)) }
        if self.player === player { self.player = nil }
    }

    // MARK: Words

    /// Apple's newer recognizer when its files for the language are here already, else the older one, which knows
    /// more languages and may ask Apple's servers.
    static func words(in file: URL, language: String) async throws -> String {
        let installed = await AppleEars.installed(language)
        if SpeechTranscriber.isAvailable, let locale = await AppleEars.locale(language), installed,
           let text = try? await transcribe(file, locale: locale) {
            return text
        }
        return try await recognize(file, language: language)
    }

    private nonisolated static func transcribe(_ file: URL, locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let analyzer = try await SpeechAnalyzer(inputAudioFile: AVAudioFile(forReading: file), modules: [transcriber], finishAfterFile: true)
        var text = ""
        for try await result in transcriber.results where result.isFinal { text += String(result.text.characters) }
        withExtendedLifetime(analyzer) {}
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func recognize(_ file: URL, language: String) async throws -> String {
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: AppleEars.preferred(language))) else {
            throw MadeFailure(message: "Speech recognition on this device doesn't know \(name).")
        }
        let allowed = await withCheckedContinuation { go in SFSpeechRecognizer.requestAuthorization { go.resume(returning: $0 == .authorized) } }
        guard allowed else { throw MadeFailure(message: "Allow speech recognition for Pier in the Settings app.") }
        guard recognizer.isAvailable else { throw MadeFailure(message: "Speech recognition isn't available right now.") }
        if recognizer.supportsOnDeviceRecognition, let text = try? await recognize(file, with: recognizer, here: true) { return text }
        return try await recognize(file, with: recognizer, here: false)
    }

    private nonisolated static func recognize(_ file: URL, with recognizer: SFSpeechRecognizer, here: Bool) async throws -> String {
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = here
        let once = Once()
        return try await withCheckedThrowingContinuation { go in
            recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    // 1110: nothing was said.
                    let silent = (error as NSError).code == 1110
                    if once.first() { silent ? go.resume(returning: "") : go.resume(throwing: error) }
                } else if let result, result.isFinal, once.first() {
                    go.resume(returning: result.bestTranscription.formattedString)
                }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }
}

/// When someone has stopped talking: a pause after they began. Levels are in dB, 0 the loudest.
struct TakeEnd {
    static let pause = 1.3
    private var floor = -50.0
    private var spokeAt: Double?

    mutating func isOver(level: Double, at time: Double) -> Bool {
        // The first moments tell how loud the room is.
        if time < 0.25 { floor = min(max(level, -60), -35); return false }
        floor = min(floor, level)
        if level > max(floor, -60) + 12 { spokeAt = time; return false }
        guard let spokeAt else { return false }
        return time - spokeAt > Self.pause
    }
}

#if DEBUG
/// `-debugRoute voicetest`, with `-sublingTake <sound file>` and `-sublingTakeLang es` to have a file read too.
enum SublingVoiceSelfTest {
    static func run() async {
        var failed: [String] = []
        func over(_ levels: [(Double, Double)]) -> Double? {
            var end = TakeEnd()
            return levels.first { end.isOver(level: $0.1, at: $0.0) }?.0
        }
        let steps = { (from: Double, to: Double, level: Double) in stride(from: from, to: to, by: 0.1).map { ($0, level) } }
        if over(steps(0, 8, -48)) != nil { failed.append("silence alone must not end a take") }
        let said = over(steps(0, 1, -48) + steps(1, 3, -20) + steps(3, 8, -47))
        if said == nil || abs(said! - 4.3) > 0.25 { failed.append("ends after a pause: \(String(describing: said))") }
        if over(steps(0, 1, -48) + steps(1, 2, -20) + steps(2, 3, -47) + steps(3, 4, -20)) != nil { failed.append("a short breath must not end it") }
        let loud = over(steps(0, 1, -32) + steps(1, 3, -12) + steps(3, 8, -33))
        if loud == nil { failed.append("a loud room") }
        print("[VoiceTest] \(4 - failed.count) passed, \(failed.count) failed \(failed)")
        if let path = UserDefaults.standard.string(forKey: "sublingTake") {
            do {
                let text = try await SublingVoice.words(in: URL(fileURLWithPath: path), language: UserDefaults.standard.string(forKey: "sublingTakeLang") ?? "en")
                print("[VoiceTest] heard: \(text)")
            } catch { print("[VoiceTest] not heard: \(error.localizedDescription) \(error)") }
        }
    }
}
#endif
