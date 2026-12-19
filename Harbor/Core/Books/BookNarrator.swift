import AVFoundation
import Observation
import UIKit

/// Reads a book aloud with the voices of the phone, sentence by sentence and part after part. It needs no page on the
/// screen, so it goes on with the screen locked.
@Observable @MainActor
final class BookNarrator {
    enum Sleep: Equatable { case at(Date), chapterEnd }
    static let speeds: [Double] = [0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]
    private static let voicesKey = "books.voices", speedKey = "books.voiceSpeed"
    private static let ahead = 3

    private(set) var isActive = false
    private(set) var isPlaying = false
    private(set) var isLoading = false
    /// Something the reader should know, in a short sentence.
    private(set) var note: String?
    private(set) var part = 0
    private(set) var index = 0
    private(set) var page: SpokenPage?
    private(set) var voice: AVSpeechSynthesisVoice?
    private(set) var sleep: Sleep?
    var speed: Double {
        didSet {
            guard speed != oldValue else { return }
            space.defaults.set(speed, forKey: Self.speedKey)
            if isPlaying { speak() }
            publish()
        }
    }

    /// Called for every sentence that begins.
    @ObservationIgnored var said: (_ part: Int, _ line: SpokenLine, _ page: SpokenPage) -> Void = { _, _, _ in }
    /// The sentences of a part, or nil after the last one.
    @ObservationIgnored var load: (Int) async throws -> SpokenPage? = { _ in nil }

    @ObservationIgnored private let space = ProfileSpace.current
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private let listener = Listener()
    @ObservationIgnored private let nowPlaying = NowPlayingController()
    @ObservationIgnored private var sayings: [ObjectIdentifier: Int] = [:]
    @ObservationIgnored private var queued = 0
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var upcoming: (part: Int, page: Task<SpokenPage?, Error>)?
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var resumeAfterCall = false
    @ObservationIgnored private var book: BookToRead?
    @ObservationIgnored private var cover: UIImage?
    @ObservationIgnored private var chapter: String?

    init() {
        speed = (ProfileSpace.current.defaults.object(forKey: Self.speedKey) as? NSNumber)?.doubleValue ?? 1
        listener.owner = self
        synth.delegate = listener
    }

    var line: SpokenLine? { page.flatMap { $0.lines.indices.contains(index) ? $0.lines[index] : nil } }

    // MARK: Starting and stopping

    /// Starts at the sentence that holds this character of the part. `playing` false only moves there.
    func start(_ book: BookToRead, part: Int, offset: Int, playing: Bool = true) {
        if !isActive { takeLockScreen(book) }
        isActive = true
        self.book = book
        quiet()
        isPlaying = playing
        open(part, offset: offset)
    }

    private func open(_ n: Int, offset: Int) {
        opening?.cancel()
        part = n
        page = nil; index = 0; note = nil
        isLoading = true
        let ready = upcoming?.part == n ? upcoming!.page : Task { try await load(n) }
        upcoming = nil
        // Between two parts nothing sounds, and a locked phone would put the app to sleep.
        let awake = UIApplication.shared.beginBackgroundTask()
        opening = Task {
            defer { UIApplication.shared.endBackgroundTask(awake) }
            do {
                let found = try await ready.value
                guard !Task.isCancelled, isActive else { return }
                guard let found else { finished(); return }
                // A page with only a picture has nothing to say.
                guard let first = found.line(at: offset) else { open(n + 1, offset: 0); return }
                page = found
                index = first
                isLoading = false
                chooseVoice()
                announce()
                if isPlaying { speak() }
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                isLoading = false
                isPlaying = false
                note = error.localizedDescription
                publish()
            }
        }
    }

    private func finished() {
        note = "The end of the book."
        isLoading = false
        isPlaying = false
        sleep = nil
        publish()
    }

    func stop() {
        guard isActive else { return }
        opening?.cancel(); upcoming?.page.cancel(); upcoming = nil
        alarm?.cancel()
        quiet()
        isActive = false; isPlaying = false; isLoading = false
        kept = [:]; note = nil; page = nil; sleep = nil; book = nil; cover = nil; chapter = nil
        nowPlaying.deactivate()
        NowPlayingController.releaseAudioSession()
    }

    private func quiet() {
        sayings.removeAll()
        pausedAt = nil
        synth.stopSpeaking(at: .immediate)
    }

    // MARK: Speaking

    private func speak() {
        quiet()
        guard let page, page.lines.indices.contains(index) else { return }
        if voice == nil { chooseVoice() }
        note = voice == nil ? "This \(CastHere.name) has no voice for this language." : nil
        guard voice != nil else { isPlaying = false; return }
        queued = index
        enqueue()
        publish()
    }

    private func enqueue() {
        guard let page else { return }
        #if DEBUG
        if kept.isEmpty { print("[Voice] \(Date().formatted(.dateTime.minute().second().secondFraction(.fractional(1)))) asked, \(voice?.name ?? "-") \(voice?.quality.rawValue ?? 0)") }
        #endif
        while queued < page.lines.count, queued < index + Self.ahead {
            let line = page.lines[queued]
            let u = AVSpeechUtterance(string: line.text)
            u.voice = voice
            u.rate = Self.rate(speed)
            u.postUtteranceDelay = (line.endsParagraph ? 0.4 : 0.05) / speed
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "debugMuted") { u.volume = 0 }
            #endif
            sayings[ObjectIdentifier(u)] = queued
            kept[queued] = u
            synth.speak(u)
            queued += 1
        }
        if page.lines.count - index < 12, upcoming == nil {
            let next = part + 1
            upcoming = (next, Task { try await load(next) })
        }
    }
    /// Held as long as they are waited for, so that no other one gets the same address.
    @ObservationIgnored private var kept: [Int: AVSpeechUtterance] = [:]

    /// The voice's own scale isn't a multiple: measured with a fixed text.
    static func rate(_ speed: Double) -> Float {
        let known: [(Double, Float)] = [(0.8, 0.3), (0.91, 0.42), (1, 0.5), (1.08, 0.52), (1.24, 0.54), (1.36, 0.56), (1.59, 0.6), (1.83, 0.65), (2.05, 0.69)]
        guard let after = known.firstIndex(where: { $0.0 >= speed }) else { return known.last!.1 }
        guard after > 0 else { return known[0].1 }
        let a = known[after - 1], b = known[after]
        return a.1 + (b.1 - a.1) * Float((speed - a.0) / (b.0 - a.0))
    }

    fileprivate func began(_ u: ObjectIdentifier) {
        guard let i = sayings[u], isPlaying else { return }
        index = i
        for old in kept.keys where old < i { kept[old] = nil }
        announce()
        enqueue()
    }

    fileprivate func ended(_ u: ObjectIdentifier) {
        guard let i = sayings.removeValue(forKey: u), isPlaying, let page, i == page.lines.count - 1 else { return }
        if sleep == .chapterEnd { sleep = nil; isPlaying = false }
        open(part + 1, offset: 0)
    }

    private func announce() {
        guard let page, let line else { return }
        said(part, line, page)
        publish()
    }

    // MARK: Controls

    func toggle() { isPlaying ? pause() : resume() }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        synth.pauseSpeaking(at: .immediate)
        pausedAt = Date()
        publish()
    }

    func resume() {
        guard isActive, !isPlaying else { return }
        isPlaying = true
        if page == nil { if !isLoading { open(part, offset: 0) }; publish(); return }
        note = nil
        // After a while the sentence is said again from its start.
        if synth.isPaused, let pausedAt, Date().timeIntervalSince(pausedAt) < 20, !sayings.isEmpty, synth.continueSpeaking() { self.pausedAt = nil; publish() } else { speak() }
    }

    func move(to i: Int) {
        guard let page else { return }
        guard i < page.lines.count else { quiet(); open(part + 1, offset: 0); return }
        if i < 0 {
            guard part > 0 else { return }
            quiet(); open(part - 1, offset: 0)
            return
        }
        quiet()
        index = i
        announce()
        if isPlaying { speak() }
    }
    func nextLine() { move(to: index + 1) }
    func previousLine() { move(to: index - 1) }
    func nextPart() { quiet(); open(part + 1, offset: 0) }
    private func skip(_ seconds: Double) { if let page { move(to: page.line(from: index, seconds: seconds)) } }
    private func seek(_ seconds: Double) { if let page { move(to: page.line(at: Int(seconds * ReadAloudText.pace)) ?? page.lines.count - 1) } }

    func setSleep(minutes: Int?) {
        alarm?.cancel()
        guard let minutes else { sleep = nil; return }
        let date = Date().addingTimeInterval(Double(minutes) * 60)
        sleep = .at(date)
        alarm = Task {
            try? await Task.sleep(until: .now + .seconds(minutes * 60), clock: .continuous)
            guard !Task.isCancelled, sleep == .at(date) else { return }
            sleep = nil
            pause()
        }
    }
    func sleepAtChapterEnd() { alarm?.cancel(); sleep = .chapterEnd }

    // MARK: Voices

    /// Voices somebody would read a book with, the best first.
    static func voices(_ language: String?) -> [AVSpeechSynthesisVoice] {
        let region = Locale.current.region?.identifier ?? ""
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { v in !v.voiceTraits.contains(.isNoveltyVoice) && (language == nil || Self.base(v.language) == language.map(Self.base)) }
            .sorted { a, b in
                if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
                let here = (a.language.hasSuffix(region), b.language.hasSuffix(region))
                if here.0 != here.1 { return here.0 }
                return (a.language, a.name) < (b.language, b.name)
            }
    }
    static func base(_ tag: String) -> String { String(tag.prefix { $0 != "-" && $0 != "_" }).lowercased() }

    private var chosen: [String: String] {
        get { space.defaults.dictionary(forKey: Self.voicesKey) as? [String: String] ?? [:] }
        set { space.defaults.set(newValue, forKey: Self.voicesKey) }
    }
    var language: String { page?.language.map(Self.base) ?? voice.map { Self.base($0.language) } ?? Self.base(Locale.current.identifier) }

    private func chooseVoice() {
        if let id = chosen[language], let v = AVSpeechSynthesisVoice(identifier: id) { voice = v; return }
        let all = Self.voices(language)
        let best = all.first
        // Among equals the system's own choice is the better one.
        let usual = AVSpeechSynthesisVoice(language: best?.language ?? language)
        voice = usual.flatMap { u in all.contains { $0.identifier == u.identifier } && u.quality.rawValue >= (best?.quality.rawValue ?? 0) ? u : nil } ?? best
    }

    func use(_ v: AVSpeechSynthesisVoice) {
        chosen[language] = v.identifier
        voice = v
        if isPlaying { speak(); return }
        // Nothing is being read: let the new voice say the sentence that is next.
        quiet()
        guard let line else { return }
        let u = AVSpeechUtterance(string: String(line.text.prefix(120)))
        u.voice = v; u.rate = Self.rate(speed)
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugMuted") { u.volume = 0 }
        #endif
        synth.speak(u)
    }

    // MARK: Lock screen

    private func takeLockScreen(_ book: BookToRead) {
        nowPlaying.activate(handlers: .init(
            play: { [weak self] in self?.resume() }, pause: { [weak self] in self?.pause() }, toggle: { [weak self] in self?.toggle() },
            skip: { [weak self] in self?.skip($0) }, seek: { [weak self] in self?.seek($0) }, next: { [weak self] in self?.nextPart() },
            interruptionBegan: { [weak self] in self?.resumeAfterCall = self?.isPlaying == true; self?.pause() },
            interruptionEnded: { [weak self] resume in if resume, self?.resumeAfterCall == true { self?.resume() }; self?.resumeAfterCall = false },
            outputLost: { [weak self] in self?.pause() },
            replaced: { [weak self] in self?.stop() }), seekStep: 15, seekBackStep: 15, isLive: false)
        nowPlaying.setMetadata(title: book.title, subtitle: book.author, artwork: nil, isLive: false)
        nowPlaying.setAudio(cover: nil, chapter: nil)
        Task {
            guard let url = book.cover.flatMap(URL.init(string:)), let image = await MangaImageLoader.shared.image(url, widthPx: 900), isActive, self.book?.id == book.id else { return }
            cover = image
            nowPlaying.setAudio(cover: image, chapter: chapter)
        }
    }

    func setChapter(_ title: String?) {
        guard title != chapter else { return }
        chapter = title
        nowPlaying.setAudio(cover: cover, chapter: title)
    }

    private func publish() {
        guard let page, let line else { nowPlaying.update(position: 0, duration: 0, rate: speed, paused: !isPlaying); return }
        nowPlaying.update(position: Double(line.start) / ReadAloudText.pace, duration: Double(page.length) / ReadAloudText.pace, rate: speed, paused: !isPlaying)
    }

    private final class Listener: NSObject, AVSpeechSynthesizerDelegate {
        weak var owner: BookNarrator?
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            #if DEBUG
            print("[Voice] \(Date().formatted(.dateTime.minute().second().secondFraction(.fractional(1)))) begins: \(utterance.speechString.prefix(40))")
            #endif
            Task { @MainActor [weak owner] in owner?.began(id) }
        }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            Task { @MainActor [weak owner] in owner?.ended(id) }
        }
    }
}
