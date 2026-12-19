import Foundation

/// A title as it is compared: letters and numbers of any alphabet, without the mark of a coloured release.
/// The desktop app's lib/manga/title.ts does the same.
enum MangaTitleKey {
    private static let colors: Set<String> = ["color", "colour", "colored", "coloured", "colorized", "colorised"]
    private static let editions: Set<String> = ["official", "full", "complete", "digital", "comics", "fan", "long", "strip", "webtoon", "version", "ver", "volume", "vol", "edition"]
    private static let bracketed = try! NSRegularExpression(pattern: "[\\(\\[\\{｛【（]\\s*([^\\)\\]\\}｝】）]*?)\\s*[\\)\\]\\}｝】）]")
    private static let suffix = try! NSRegularExpression(
        pattern: "\\s*(?:\\s[-\\u2013\\u2014]\\s*|:\\s+)(?:digital colou?red comics|official colou?r(?:ed)?|fan colou?red|colou?red edition|long strip official colou?red)\\s*$",
        options: .caseInsensitive)

    static func of(_ title: String) -> String {
        let letters = withoutColor(title).lowercased().unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: true
            default: false
            }
        }
        return String(String.UnicodeScalarView(letters))
    }

    private static func withoutColor(_ title: String) -> String {
        var out = title
        for match in bracketed.matches(in: title, range: NSRange(title.startIndex..., in: title)).reversed() {
            guard let whole = Range(match.range, in: title), let inner = Range(match.range(at: 1), in: title) else { continue }
            if isColor(title[inner]) { out.removeSubrange(whole) }
        }
        if let match = suffix.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)), let range = Range(match.range, in: out) { out.removeSubrange(range) }
        return out.contains(where: \.isLetter) || out.contains(where: \.isNumber) ? out : title
    }
    private static func isColor(_ inner: Substring) -> Bool {
        let words = inner.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        return words.contains(where: colors.contains) && words.allSatisfy { colors.contains($0) || editions.contains($0) || $0.allSatisfy(\.isNumber) }
    }
}
