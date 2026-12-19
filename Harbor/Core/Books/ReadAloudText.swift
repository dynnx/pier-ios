import Foundation
import NaturalLanguage

/// One sentence of a page. `start` and `end` count the characters of the page that aren't spaces, which is the same in the
/// HTML here and on the page in the web view, so the sentence can be found there again.
struct SpokenLine: Equatable, Sendable {
    var text: String
    var start: Int
    var end: Int
    /// The last sentence of a paragraph is followed by a longer pause.
    var endsParagraph = false
}

/// A page cut into sentences.
struct SpokenPage: Equatable, Sendable {
    var lines: [SpokenLine]
    /// All characters of the page that aren't spaces.
    var length: Int
    /// "en", "es"…: what most of the page is written in.
    var language: String?

    /// The sentence at this place, or the first one after it.
    func line(at offset: Int) -> Int? { lines.firstIndex { $0.end > offset } }
    /// The sentence that is said about this many seconds before or after another one.
    func line(from index: Int, seconds: Double) -> Int {
        guard lines.indices.contains(index) else { return 0 }
        let wanted = lines[index].start + Int(seconds * ReadAloudText.pace)
        let found = line(at: max(0, wanted)) ?? lines.count - 1
        // A skip always moves, even when the sentence is a long one.
        return seconds > 0 ? min(lines.count - 1, max(found, index + 1)) : max(0, min(found, index - 1))
    }
}

enum ReadAloudText {
    /// Characters without spaces said in a second at normal speed, for the clock on the lock screen.
    static let pace = 12.5
    /// A page can hold a sentence that never ends. The voice gets it in pieces it can be paused and found in.
    static let longest = 400

    static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || (unit >= 0x09 && unit <= 0x0D && unit != 0x0B) || unit == 0xA0 }

    /// `html` is what the page shows, its heading included.
    static func page(_ html: String) -> SpokenPage {
        var lines: [SpokenLine] = [], count = 0
        var paragraph: [UInt16] = [], places: [Int] = []
        func close() {
            defer { paragraph.removeAll(keepingCapacity: true); places.removeAll(keepingCapacity: true) }
            let first = lines.count
            lines += sentences(paragraph, places)
            if lines.count > first { lines[lines.count - 1].endsParagraph = true }
        }
        BookHTML.walk(html) { text, aside in
            for unit in text.utf16 {
                let space = isSpace(unit)
                if !aside, unit != 0xAD { paragraph.append(space ? 0x20 : unit); places.append(count) }
                else if space { paragraph.append(0x20); places.append(count) }
                if !space { count += 1 }
            }
        } block: { close() }
        close()
        let sample = String(lines.prefix(60).map(\.text).joined(separator: " ").prefix(3000))
        let rec = NLLanguageRecognizer()
        rec.processString(sample)
        return SpokenPage(lines: lines, length: count, language: sample.isEmpty ? nil : rec.dominantLanguage?.rawValue)
    }

    private static func sentences(_ units: [UInt16], _ places: [Int]) -> [SpokenLine] {
        let text = String(decoding: units, as: UTF16.self)
        // A paragraph without a letter or a digit, like "* * *", is a break in the story.
        guard text.contains(where: { $0.isLetter || $0.isNumber }), text.utf16.count == units.count else { return [] }
        var ranges: [Range<Int>] = []
        let cutter = NLTokenizer(unit: .sentence)
        cutter.string = text
        cutter.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
            ranges.append(r.lowerBound.utf16Offset(in: text)..<r.upperBound.utf16Offset(in: text))
            return true
        }
        var out: [SpokenLine] = []
        for range in ranges.flatMap({ pieces(units, $0) }) {
            var a = range.lowerBound, b = range.upperBound
            while a < b, units[a] == 0x20 { a += 1 }
            while b > a, units[b - 1] == 0x20 { b -= 1 }
            guard a < b else { continue }
            let said = String(decoding: units[a..<b], as: UTF16.self).replacingOccurrences(of: " +", with: " ", options: .regularExpression)
            // A lone quote mark or dash belongs to the sentence before it.
            if !said.contains(where: { $0.isLetter || $0.isNumber }) { if !out.isEmpty { out[out.count - 1].end = places[b - 1] + 1 }; continue }
            // "Is it?" she asked: one sentence, though the cutter stops after the question mark.
            if let last = out.last, let close = last.text.last, "\u{201D}\u{2019}\"'\u{00BB}".contains(close),
               said.first?.isLowercase == true, last.text.count + said.count < longest {
                out[out.count - 1] = SpokenLine(text: last.text + " " + said, start: last.start, end: places[b - 1] + 1)
                continue
            }
            out.append(SpokenLine(text: said, start: places[a], end: places[b - 1] + 1))
        }
        return out
    }

    /// Cuts a very long sentence at a comma or a space.
    private static func pieces(_ units: [UInt16], _ range: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = [], a = range.lowerBound
        let stops: Set<UInt16> = [0x2C, 0x3B, 0x3A, 0x3001, 0xFF0C, 0xFF1B]
        while range.upperBound - a > longest {
            let window = (a + longest / 3)..<(a + longest)
            let cut = window.last { stops.contains(units[$0]) } ?? window.last { units[$0] == 0x20 } ?? window.upperBound - 1
            // Never between the two halves of one character.
            let end = UTF16.isLeadSurrogate(units[cut]) ? cut : cut + 1
            out.append(a..<end)
            a = end
        }
        out.append(a..<range.upperBound)
        return out
    }
}

/// What the reader asks of the page in the web view. It runs apart from the page, which itself may run nothing.
enum ReadAloudPage {
    static let mark = "pier-read"

    private static let find = """
    const space = c => c === 32 || (c >= 9 && c <= 13 && c !== 11) || c === 160;
    if (!window.pierText) {
      const list = []; let n = 0;
      const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) {
        const t = walk.currentNode;
        if (t.parentElement.closest('.harbor-next')) continue;
        let k = 0; const s = t.data;
        for (let i = 0; i < s.length; i++) if (!space(s.charCodeAt(i))) k++;
        if (k) { list.push({ t, from: n, to: n + k }); n += k; }
      }
      window.pierText = list;
    }
    const spot = (offset, after) => {
      const e = window.pierText.find(e => after ? e.to >= offset : e.to > offset);
      if (!e) return null;
      let k = e.from; const s = e.t.data;
      for (let i = 0; i < s.length; i++) if (!space(s.charCodeAt(i))) { if (after ? ++k === offset : k++ === offset) return [e.t, after ? i + 1 : i]; }
      return null;
    };

    """

    /// Colours a sentence and answers where it stands on the page: [top, bottom].
    static let show = find + """
    const a = spot(start, false), b = spot(end, true);
    if (!a || !b) return null;
    const r = new Range(); r.setStart(a[0], a[1]); r.setEnd(b[0], b[1]);
    CSS.highlights.set('\(mark)', new Highlight(r));
    // A new mark alone doesn't make the page paint: without this it could show 15 seconds late.
    const body = document.body.style; body.opacity = body.opacity === '0.999' ? '1' : '0.999';
    requestAnimationFrame(() => {});
    const box = r.getBoundingClientRect();
    return [box.top + window.scrollY, box.bottom + window.scrollY];
    """
    static let clear = "CSS.highlights.delete('\(mark)');"
    /// The first character below `from`, a height on the page.
    static let first = find + """
    const top = from - window.scrollY;
    for (const e of window.pierText) {
      const r = new Range(); r.selectNodeContents(e.t);
      if (r.getBoundingClientRect().bottom <= top) continue;
      const s = e.t.data; let k = 0;
      for (let i = 0; i < s.length; i++) {
        if (space(s.charCodeAt(i))) continue;
        r.setStart(e.t, i); r.setEnd(e.t, i + 1);
        if (r.getBoundingClientRect().top >= top) return e.from + k;
        k++;
      }
    }
    return null;
    """
}
