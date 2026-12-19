import AVFoundation
import Foundation
import Speech

// Subtitles made from the sound, part 2 of 3: from sound to words.

/// A recognized word (or, in Chinese and Japanese, a piece of one) with its place in the sound.
struct MadeWord: Equatable {
    var text: String
    var start: Double
    var end: Double
}

struct MadeFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Something that turns 16 kHz mono sound into words.
protocol MadeEars: AnyObject {
    var onEvent: ((MadeEarsEvent) -> Void)? { get set }
    func start()
    /// 16-bit samples; their time is how much came before them. `stream`: the moment of the stream they come from.
    func push(_ sound: Data, at stream: Double?)
    func stop()
}

enum MadeEarsEvent {
    /// Getting the speech files of a language, 0…1 when known. Only the first time.
    case loading(Double?)
    case ready
    /// What was heard of the current stretch (from…to, seconds of sound). Each one replaces the one before until it is
    /// final. The times of words are only exact then.
    case words([MadeWord], final: Bool, from: Double, to: Double)
    case failed(String)
}

/// Apple's own speech recognition, on this iPhone: free, nothing goes out, nothing is kept. The same as in Subling's
/// Mac app (Ears.swift there).
enum AppleEars {
    static let tooOld = "Making subtitles needs iOS 26 or later. Update this iPhone in Settings."

    /// Why this iPhone can't listen to `language`; nil when it can.
    static func problem(_ language: String) async -> String? {
        guard #available(iOS 26, macOS 26, *) else { return tooOld }
        guard SpeechTranscriber.isAvailable else { return "This iPhone can't turn speech into text." }
        if await locale(language) != nil { return nil }
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        return "Apple's speech recognition on iPhone doesn't know \(name)."
    }

    /// The language's speech files are on this iPhone already (else they have to be downloaded from Apple first).
    static func installed(_ language: String) async -> Bool {
        guard let locale = await locale(language) else { return true }
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
    }

    static func make(_ language: String, live: Bool) -> MadeEars? {
        guard #available(iOS 26, macOS 26, *) else { return nil }
        return AppleTranscriber(language, live: live)
    }

    @available(iOS 26, macOS 26, *)
    static func locale(_ language: String) async -> Locale? {
        let wanted = Locale(identifier: preferred(language))
        // The answer is the nearest one it has, which may be another language.
        guard let found = await SpeechTranscriber.supportedLocale(equivalentTo: wanted), base(found.identifier(.bcp47)) == base(preferred(language)) else { return nil }
        return found
    }

    /// Subling's language codes ("es", "zh-TW") as Apple's locales.
    static func preferred(_ language: String) -> String {
        let known = ["en": "en-US", "es": "es-ES", "pt": "pt-BR", "pt-pt": "pt-PT", "fr": "fr-FR", "de": "de-DE", "it": "it-IT", "ja": "ja-JP",
                     "ko": "ko-KR", "zh": "zh-CN", "zh-cn": "zh-CN", "zh-tw": "zh-TW", "yue": "yue-CN", "ru": "ru-RU", "ar": "ar-SA", "nl": "nl-NL",
                     "tr": "tr-TR", "pl": "pl-PL", "sv": "sv-SE", "uk": "uk-UA", "vi": "vi-VN", "th": "th-TH", "id": "id-ID", "hi": "hi-IN",
                     "no": "nb-NO", "da": "da-DK", "fi": "fi-FI", "el": "el-GR", "he": "he-IL", "cs": "cs-CZ", "ro": "ro-RO", "hu": "hu-HU",
                     "sk": "sk-SK", "hr": "hr-HR", "ca": "ca-ES", "ms": "ms-MY"]
        return known[language.lowercased()] ?? language
    }
    private static func base(_ tag: String) -> String { String(tag.lowercased().prefix { $0 != "-" && $0 != "_" }) }
}

@available(iOS 26, macOS 26, *)
private final class AppleTranscriber: MadeEars, @unchecked Sendable {
    var onEvent: ((MadeEarsEvent) -> Void)?
    private let language: String
    private let live: Bool
    private let sound: AsyncStream<Data>
    private let feed: AsyncStream<Data>.Continuation
    private var task: Task<Void, Never>?

    init(_ language: String, live: Bool) {
        self.language = language
        self.live = live
        (sound, feed) = AsyncStream<Data>.makeStream()
    }

    func push(_ sound: Data, at stream: Double?) { feed.yield(sound) }

    func stop() {
        onEvent = nil
        feed.finish()
        task?.cancel()
    }

    func start() {
        task = Task(priority: .utility) { [self] in
            do { try await run() } catch is CancellationError {} catch { onEvent?(.failed(error.localizedDescription)) }
        }
    }

    private func run() async throws {
        guard let locale = await AppleEars.locale(language) else { throw MadeFailure(message: "Apple's speech recognition doesn't know this language.") }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: live ? [.volatileResults, .fastResults] : [],
                                            attributeOptions: [.audioTimeRange])
        try await install(transcriber, locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw MadeFailure(message: "Apple's speech recognition isn't ready. Try again in a moment.")
        }
        let converter = MadeFormat(to: format)
        let (input, output) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .utility, modelRetention: .whileInUse))
        let reader = Task { [weak self] in
            for try await result in transcriber.results {
                let words = result.text.runs.map { run in
                    let time = run.audioTimeRange ?? result.range
                    return MadeWord(text: String(result.text[run.range].characters), start: time.start.seconds, end: time.end.seconds)
                }
                self?.onEvent?(.words(words.filter { $0.start.isFinite && $0.end.isFinite }, final: result.isFinal, from: result.range.start.seconds, to: result.range.end.seconds))
            }
        }
        defer {
            output.finish()
            reader.cancel()
        }
        try await analyzer.start(inputSequence: input)
        onEvent?(.ready)
        for await data in sound {
            try Task.checkCancellation()
            if let buffer = converter.buffer(data) { output.yield(AnalyzerInput(buffer: buffer)) }
        }
        // The only way out is `stop()`: what was not finished by then is not needed any more.
        await analyzer.cancelAndFinishNow()
    }

    /// The first time, the language's speech files come from Apple. An app may hold only a few languages at once.
    private func install(_ transcriber: SpeechTranscriber, _ locale: Locale) async throws {
        func request() async throws -> AssetInstallationRequest? { try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) }
        var found: AssetInstallationRequest?
        do { found = try await request() } catch {
            for other in await AssetInventory.reservedLocales where other.identifier(.bcp47) != locale.identifier(.bcp47) {
                _ = await AssetInventory.release(reservedLocale: other)
            }
            found = try await request()
        }
        guard let request = found else { return }
        onEvent?(.loading(nil))
        let progress = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self?.onEvent?(.loading(request.progress.fractionCompleted)) }
            }
        }
        defer { progress.cancel() }
        try await request.downloadAndInstall()
    }
}

/// 16 kHz mono 16-bit sound as the recognizer wants it (the same, on every device seen so far).
private final class MadeFormat {
    private let from = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: MadeSound.rate, channels: 1, interleaved: true)!
    private let to: AVAudioFormat
    private let converter: AVAudioConverter?

    init(to: AVAudioFormat) {
        self.to = to
        converter = to == from ? nil : AVAudioConverter(from: from, to: to)
        converter?.primeMethod = .none
    }

    func buffer(_ data: Data) -> AVAudioPCMBuffer? {
        let count = data.count / 2
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        data.withUnsafeBytes { raw in _ = memcpy(buffer.int16ChannelData![0], raw.baseAddress!, count * 2) }
        guard let converter else { return buffer }
        let room = AVAudioFrameCount((Double(count) * to.sampleRate / from.sampleRate).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: room) else { return nil }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            given = true
            return buffer
        }
        return out.frameLength > 0 ? out : nil
    }
}

/// Words that have no times of their own yet get the moment they were first heard.
struct MadeStamps {
    private let dense: Bool
    private var words: [MadeWord] = []

    init(_ language: String) { dense = ["ja", "zh", "yu", "th"].contains(String(language.lowercased().prefix(2))) }

    mutating func clear() { words = [] }

    /// `text`: all of the current stretch, which began at `from`; `now`: how far the sound has been listened to.
    mutating func stamp(_ text: String, from: Double, now: Double) -> [MadeWord] {
        var parts: [String] = []
        if dense { parts = text.map(String.init) } else {
            for character in text {
                if character.isWhitespace, parts.last?.contains(where: { !$0.isWhitespace }) != false { parts.append("") }
                if parts.isEmpty { parts.append("") }
                parts[parts.count - 1].append(character)
            }
        }
        var out = zip(parts, words).map { MadeWord(text: $0, start: $1.start, end: $1.end) }
        let fresh = parts.dropFirst(out.count)
        let begin = max(out.last?.end ?? from, now - Double(fresh.count) * (dense ? 0.15 : 0.4), 0)
        let step = max(0.02, (now - begin) / Double(max(1, fresh.count)))
        for (index, part) in fresh.enumerated() {
            out.append(MadeWord(text: part, start: begin + Double(index) * step, end: begin + Double(index + 1) * step))
        }
        words = out
        return out
    }
}
