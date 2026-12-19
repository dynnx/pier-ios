import Foundation

/// Makes a page of a book safe to show. Books and novel sites are strangers' HTML, so this keeps a list of harmless
/// tags and throws the rest away: no scripts, styles, frames, forms, event handlers, or anything loaded from outside.
enum BookHTML {
    private static let kept: Set<String> = [
        "p", "br", "hr", "div", "span", "h1", "h2", "h3", "h4", "h5", "h6", "em", "strong", "i", "b", "u", "s", "small", "sub", "sup", "q", "cite", "blockquote",
        "ul", "ol", "li", "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption", "pre", "code", "a", "img", "figure", "figcaption",
        "section", "article", "aside", "header", "footer", "ruby", "rt", "rp", "center", "del", "ins", "mark", "abbr", "dfn", "kbd", "var", "wbr",
    ]
    private static let empty: Set<String> = ["br", "hr", "img", "wbr"]
    /// Left out together with everything inside them.
    private static let dropped: Set<String> = [
        "script", "style", "iframe", "object", "embed", "noscript", "template", "form", "button", "select", "textarea", "audio", "video", "canvas", "math", "head", "title", "frameset",
    ]

    struct Result { var html: String; var pictures: Int }

    /// `picture` turns an image address into one that may be shown, or nil to leave it out.
    /// `link` does the same for links inside the book; links to elsewhere lose their address.
    static func clean(_ html: String, picture: (String) -> String?, link: (String) -> String? = { _ in nil }) -> Result {
        var out = "", pictures = 0, open: [String] = [], skipping: (tag: String, depth: Int)?, inSvg = 0
        out.reserveCapacity(html.utf8.count)
        scan(html) { token in
            switch token {
            case .text(let t):
                if skipping == nil, inSvg == 0 { out += escape(t) }
            case .open(let name, let attributes, let closed):
                if let s = skipping {
                    if s.tag == name, !closed { skipping = (name, s.depth + 1) }
                    return
                }
                if dropped.contains(name) { if !closed { skipping = (name, 1) }; return }
                // Covers are often an SVG around one picture; only the picture is kept.
                if name == "svg" { if !closed { inSvg += 1 }; return }
                if name == "img" || name == "image" {
                    guard let raw = attributes["src"] ?? attributes["xlink:href"] ?? attributes["href"], let url = picture(raw) else { return }
                    out += "<img src=\"\(attribute(url))\""
                    if let alt = attributes["alt"], !alt.isEmpty { out += " alt=\"\(attribute(alt))\"" }
                    out += ">"
                    pictures += 1
                    return
                }
                guard inSvg == 0, kept.contains(name) else { return }
                out += "<" + name
                if let id = attributes["id"] ?? (name == "a" ? attributes["name"] : nil), !id.isEmpty, id.count < 200 { out += " id=\"\(attribute(id))\"" }
                if name == "a", let href = attributes["href"], let url = link(href) { out += " href=\"\(attribute(url))\"" }
                if let dir = attributes["dir"]?.lowercased(), dir == "rtl" || dir == "ltr" { out += " dir=\"\(dir)\"" }
                if let lang = attributes["lang"] ?? attributes["xml:lang"], lang.range(of: "^[A-Za-z0-9-]{1,20}$", options: .regularExpression) != nil { out += " lang=\"\(lang)\"" }
                for span in ["colspan", "rowspan"] { if let n = attributes[span].flatMap({ Int($0) }), (2...50).contains(n) { out += " \(span)=\"\(n)\"" } }
                out += ">"
                if empty.contains(name) { return }
                if closed { out += "</\(name)>" } else { open.append(name) }
            case .close(let name):
                if let s = skipping {
                    if s.tag == name { skipping = s.depth > 1 ? (name, s.depth - 1) : nil }
                    return
                }
                if name == "svg" { inSvg = max(0, inSvg - 1); return }
                guard let at = open.lastIndex(of: name) else { return }
                while open.count > at { out += "</\(open.removeLast())>" }
            }
        }
        while let name = open.popLast() { out += "</\(name)>" }
        return Result(html: out, pictures: pictures)
    }

    /// Plain text as paragraphs.
    static func paragraphs(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = lines.contains("\n\n") ? lines.components(separatedBy: "\n\n") : lines.components(separatedBy: "\n")
        return blocks.compactMap { b in
            let t = b.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : "<p>" + escape(t).replacingOccurrences(of: "\n", with: "<br>") + "</p>"
        }.joined(separator: "\n")
    }

    /// The words alone.
    static func plainText(_ html: String) -> String {
        var out = "", skipping: String?
        scan(html) { token in
            switch token {
            case .text(let t): if skipping == nil { out += t }
            case .open(let name, _, let closed):
                if skipping == nil, dropped.contains(name), !closed { skipping = name }
                if ["br", "p", "div", "li", "tr", "h1", "h2", "h3", "h4"].contains(name) { out += "\n" }
            case .close(let name): if skipping == name { skipping = nil }
            }
        }
        return out.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " ?\\n[ \\n]*", with: "\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Reading aloud

    private static let blocks: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "ul", "ol", "li", "dl", "dt", "dd", "table", "caption", "tr", "td", "th", "pre", "figure", "figcaption",
        "section", "article", "aside", "header", "footer", "center", "hr", "img",
    ]

    /// The text of a cleaned page in reading order. `aside` is text that is shown but not said: the small reading over a
    /// character, and the number of a footnote. `block` comes between paragraphs.
    static func walk(_ html: String, text: (_ text: String, _ aside: Bool) -> Void, block: () -> Void) {
        var quiet = 0, note: String?, breaks = 0
        scan(html) { token in
            switch token {
            case .text(let t):
                if note != nil { note! += t } else { text(t, quiet > 0) }
                if !t.allSatisfy(\.isWhitespace) { breaks = 0 }
            case .open(let name, _, let closed):
                if name == "br" { breaks += 1; if breaks > 1 { block() } else { text(" ", true) } }
                if blocks.contains(name) { block() }
                if name == "rt" || name == "rp", !closed { quiet += 1 }
                if name == "sup", !closed, note == nil { note = "" }
            case .close(let name):
                if name == "rt" || name == "rp" { quiet = max(0, quiet - 1) }
                if name == "sup", let n = note { note = nil; text(n, quiet > 0 || !n.contains(where: \.isLetter)) }
                if blocks.contains(name) { block() }
            }
        }
        if let note { text(note, true) }
    }

    // MARK: Reading tags

    private enum Token { case text(String), open(String, [String: String], closed: Bool), close(String) }

    private static func scan(_ html: String, _ emit: (Token) -> Void) {
        let s = Array(html.utf8)
        var i = 0, textStart = 0
        func string(_ a: Int, _ b: Int) -> String { a < b ? String(decoding: s[a..<b], as: UTF8.self) : "" }
        func flush(_ end: Int) { if textStart < end { emit(.text(unescape(string(textStart, end)))) } }
        func isLetter(_ c: UInt8) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A }
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || (c >= 0x09 && c <= 0x0D) }
        func find(_ mark: String, from: Int) -> Int? {
            let m = Array(mark.utf8)
            guard s.count >= m.count, from <= s.count - m.count else { return nil }
            for j in from...(s.count - m.count) where s[j] == m[0] && (0..<m.count).allSatisfy({ s[j + $0] == m[$0] }) { return j }
            return nil
        }
        while i < s.count {
            guard s[i] == UInt8(ascii: "<"), i + 1 < s.count else { i += 1; continue }
            let c = s[i + 1]
            if c == UInt8(ascii: "!") || c == UInt8(ascii: "?") {
                flush(i)
                if i + 3 < s.count, s[i + 2] == UInt8(ascii: "-"), s[i + 3] == UInt8(ascii: "-") { i = find("-->", from: i + 4).map { $0 + 3 } ?? s.count }
                else if s[i...].starts(with: Array("<![CDATA[".utf8)) {
                    let end = find("]]>", from: i + 9) ?? s.count
                    emit(.text(string(i + 9, end)))
                    i = min(s.count, end + 3)
                } else { i = find(">", from: i).map { $0 + 1 } ?? s.count }
                textStart = i
                continue
            }
            let closing = c == UInt8(ascii: "/")
            var j = i + (closing ? 2 : 1)
            guard j < s.count, isLetter(s[j]) else { i += 1; continue }
            flush(i)
            let nameStart = j
            while j < s.count, !isSpace(s[j]), s[j] != UInt8(ascii: ">"), s[j] != UInt8(ascii: "/") { j += 1 }
            var name = string(nameStart, j).lowercased()
            if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
            var attributes: [String: String] = [:], closed = false
            while j < s.count, s[j] != UInt8(ascii: ">") {
                if isSpace(s[j]) { j += 1; continue }
                if s[j] == UInt8(ascii: "/") { closed = j + 1 < s.count && s[j + 1] == UInt8(ascii: ">"); j += 1; continue }
                let a = j
                while j < s.count, !isSpace(s[j]), s[j] != UInt8(ascii: "="), s[j] != UInt8(ascii: ">"), s[j] != UInt8(ascii: "/") || j == a { j += 1 }
                let key = string(a, j).lowercased()
                while j < s.count, isSpace(s[j]) { j += 1 }
                var value = ""
                if j < s.count, s[j] == UInt8(ascii: "=") {
                    j += 1
                    while j < s.count, isSpace(s[j]) { j += 1 }
                    if j < s.count, s[j] == UInt8(ascii: "\"") || s[j] == UInt8(ascii: "'") {
                        let quote = s[j], b = j + 1
                        j = b
                        while j < s.count, s[j] != quote { j += 1 }
                        value = string(b, j); j += 1
                    } else {
                        let b = j
                        while j < s.count, !isSpace(s[j]), s[j] != UInt8(ascii: ">") { j += 1 }
                        value = string(b, j)
                    }
                }
                if attributes[key] == nil, attributes.count < 60 { attributes[key] = unescape(value) }
            }
            i = min(s.count, j + 1)
            textStart = i
            if closing { emit(.close(name)) } else {
                emit(.open(name, attributes, closed: closed))
                // What is inside these is not markup, so a "<" in a script can't end it early.
                if ["script", "style", "textarea", "title"].contains(name), !closed {
                    var k = i
                    let end = Array("</\(name)".utf8)
                    while k < s.count, !(s[k] == end[0] && k + end.count <= s.count && (0..<end.count).allSatisfy { (s[k + $0] | 0x20) == (end[$0] | 0x20) }) { k += 1 }
                    i = k; textStart = k
                }
            }
        }
        flush(s.count)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    private static func attribute(_ s: String) -> String { escape(s).replacingOccurrences(of: "\"", with: "&quot;") }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "mdash": "\u{2014}", "ndash": "\u{2013}", "hellip": "\u{2026}", "lsquo": "\u{2018}", "rsquo": "\u{2019}",
        "ldquo": "\u{201C}", "rdquo": "\u{201D}", "sbquo": "\u{201A}", "bdquo": "\u{201E}", "laquo": "\u{AB}", "raquo": "\u{BB}", "copy": "\u{A9}", "reg": "\u{AE}", "trade": "\u{2122}", "shy": "\u{AD}",
        "eacute": "\u{E9}", "egrave": "\u{E8}", "agrave": "\u{E0}", "ccedil": "\u{E7}", "uuml": "\u{FC}", "ouml": "\u{F6}", "auml": "\u{E4}", "szlig": "\u{DF}", "ntilde": "\u{F1}", "bull": "\u{2022}",
        "deg": "\u{B0}", "times": "\u{D7}", "middot": "\u{B7}", "thinsp": "\u{2009}", "ensp": "\u{2002}", "emsp": "\u{2003}", "zwnj": "\u{200C}", "zwj": "\u{200D}", "iexcl": "\u{A1}", "iquest": "\u{BF}",
    ]

    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = "", rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[rest.index(after: amp)...]
            if let end = tail.prefix(12).firstIndex(of: ";") {
                let name = String(tail[..<end])
                var value = named[name]
                if name.hasPrefix("#") {
                    let code = name.dropFirst().first.map { $0 == "x" || $0 == "X" } == true ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst())
                    value = code.flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
                }
                if let value { out += value; rest = tail[tail.index(after: end)...]; continue }
            }
            out += "&"
            rest = tail
        }
        return out + rest
    }
}
