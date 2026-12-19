#if DEBUG
import SwiftUI
import UIKit

/// `-debugRoute readtest` checks how a page is cut into sentences and found again; `-debugRoute readbook` opens a small
/// made-up book to read aloud.
@MainActor
enum ReadAloudSelfTest {
    private static var failed = 0, passed = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed += 1; print("[ReadTest] FAILED: \(what)") }
    }

    static func run() async {
        failed = 0; passed = 0
        let html = BookHTML.clean("<h1>One</h1><p>The   sea was calm. \u{201C}Is it?\u{201D} she asked.</p><p>* * *</p><p>A note<sup>12</sup> here &amp; there.<br>Same line.<br><br>New one.</p><ruby>漢<rt>かん</rt></ruby>", picture: { _ in nil }).html
        let page = ReadAloudText.page(html)
        check(page.lines.map(\.text) == ["One", "The sea was calm.", "\u{201C}Is it?\u{201D} she asked.", "A note here & there.", "Same line.", "New one.", "漢"], "sentences: \(page.lines.map(\.text))")
        // Every sentence's place, read back from the characters that aren't spaces.
        var shown = ""
        BookHTML.walk(html) { t, _ in shown += t } block: {}
        let solid = shown.utf16.filter { !ReadAloudText.isSpace($0) }
        check(solid.count == page.length, "length \(solid.count) is \(page.length)")
        for line in page.lines where !line.text.contains("note") {
            let there = String(decoding: solid[line.start..<line.end], as: UTF16.self)
            check(there == String(decoding: line.text.utf16.filter { !ReadAloudText.isSpace($0) }, as: UTF16.self), "place of \(line.text): \(there)")
        }
        check(page.lines.first?.endsParagraph == true && page.lines[1].endsParagraph == false, "paragraph ends")
        let long = ReadAloudText.page("<p>" + String(repeating: "word and another word, ", count: 80) + "</p>")
        check(long.lines.count > 3 && long.lines.allSatisfy { $0.text.utf16.count <= ReadAloudText.longest }, "a sentence without an end is cut")
        check(zip(long.lines, long.lines.dropFirst()).allSatisfy { $0.end <= $1.start }, "pieces follow one another")
        check(ReadAloudText.page("<p><img src=\"harborbook://book/a.png\"></p>").lines.isEmpty, "a picture says nothing")
        check(long.line(from: 0, seconds: 1) == 1 && long.line(from: 1, seconds: -1) == 0 && long.line(from: long.lines.count - 1, seconds: 90) == long.lines.count - 1, "skipping")
        check(ReadAloudText.page("<p>Hace mucho tiempo, en un pueblo cerca del mar, vivía una mujer con su hijo.</p>").language == "es", "Spanish is recognised")
        check(BookNarrator.rate(1) == 0.5 && BookNarrator.rate(2) > 0.65 && BookNarrator.rate(0.8) < 0.4 && BookNarrator.rate(9) < 0.7, "speeds")
        print("[ReadTest] \(passed) passed, \(failed) failed")
    }

    static func openBook() {
        NovelSources.shared.register(Sample())
        let book = BookToRead.novel(NovelSummary(sourceId: "debug", key: "sample", title: "The Lamp Keeper", author: "Pier"))
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let root = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController else { return }
        let host = UIHostingController(rootView: BookReaderView(reading: BookReading(book: book)))
        host.modalPresentationStyle = .fullScreen
        root.present(host, animated: false)
    }

    private struct Sample: NovelSource {
        let id = "debug", name = "Sample"
        func popular(page: Int) async throws -> [NovelSummary] { [] }
        func search(_ query: String, page: Int) async throws -> [NovelSummary] { [] }
        func detail(_ novel: NovelSummary) async throws -> NovelSummary { novel }
        func chapters(_ novel: NovelSummary) async throws -> [NovelChapter] { (1...3).map { NovelChapter(key: "\($0)", title: "Chapter \($0)") } }
        func content(_ chapter: NovelChapter, of novel: NovelSummary) async throws -> NovelContent {
            let lines = ["The lamp went out a little before dawn.", "Nobody in the village saw it, because nobody in the village was awake.", "Mara climbed the stairs with a can of oil in one hand and a box of matches in the other.",
                         "\"You again,\" said the gull on the railing.", "She had stopped being surprised by the gull some years ago.", "Out on the water a boat was turning, slowly, the wrong way."]
            let count = chapter.key == "1" ? 14 : 4
            return .html((0..<count).map { p in "<p>" + (0..<4).map { lines[(p * 4 + $0) % lines.count] }.joined(separator: " ") + "</p>" }.joined())
        }
    }
}
#endif
