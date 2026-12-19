import Foundation

/// One title out of another app's backup, told the same way whichever app made it.
struct ImportedManga: Equatable, Sendable {
    var title: String
    var altTitles: [String] = []
    var cover: String?
    /// AniList's and MyAnimeList's ids, when the other app was tracking the title there.
    var al: Int?
    var mal: Int?
    /// The highest chapter read; nil when none was or the app doesn't say.
    var chapter: Double?
    /// In milliseconds, 0 when unknown.
    var readAt: Double = 0
    var addedAt: Double = 0
    var categories: [String] = []
    /// False for a title that was only read, never saved.
    var saved = false
}

struct ImportedLibrary: Equatable, Sendable {
    var app: String
    var titles: [ImportedManga]
}

enum ImportProblem: String, Error { case unknown, damaged, locked, tooBig = "too-big" }

/// What the fields of a backup mean, however the app wrote them down.
enum ImportValue {
    typealias Row = [String: Any]

    static func row(_ value: Any?) -> Row { value as? Row ?? [:] }
    static func rows(_ value: Any?) -> [Row] { (value as? [Any] ?? []).map { row($0) } }

    private static func isBool(_ value: Any?) -> Bool { (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }

    static func number(_ value: Any?) -> Double? {
        let n: Double? = switch value {
        case let text as String: Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case let date as Date: date.timeIntervalSince1970
        case let n as NSNumber where !isBool(n): n.doubleValue
        default: nil
        }
        return n.flatMap { $0.isFinite ? $0 : nil }
    }
    static func isOn(_ value: Any?) -> Bool {
        (value as? NSNumber).map { $0.doubleValue != 0 } ?? ((value as? String)?.lowercased() == "true")
    }
    static func isOff(_ value: Any?) -> Bool { isBool(value) && !isOn(value) }

    /// A name to look something up by, whether the file wrote the id as text or as a number.
    static func id(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard !isBool(value), let n = value as? NSNumber else { return "" }
        return n.stringValue
    }

    private static let earliest = 631_152_000_000.0

    /// A moment in milliseconds, from a number in milliseconds or seconds; 0 when it can't be one.
    static func moment(_ value: Any?, seconds: Bool = false) -> Double {
        guard let n = number(value) else { return 0 }
        let ms = (seconds ? n * 1000 : n).rounded()
        return ms < earliest ? 0 : min(ms, (Date().timeIntervalSince1970 * 1000).rounded())
    }
    static func wholeID(_ value: Any?) -> Int? {
        guard let n = number(value), n == n.rounded(), (1...100_000_000).contains(n) else { return nil }
        return Int(n)
    }
    static func chapter(_ value: Any?) -> Double? {
        guard let n = number(value), n >= 0, n < 100_000 else { return nil }
        // Numbers kept as floats come back as 10.100000381469727.
        return (n * 1000).rounded() / 1000
    }
    static func higher(_ a: Double?, _ b: Double?) -> Double? {
        guard let a, let b else { return a ?? b }
        return max(a, b)
    }

    static func words(_ value: Any?) -> String { String(((value as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)) }
    static func names(_ title: String, _ others: [Any?]) -> [String] {
        var seen: Set<String> = [title, ""]
        return Array(others.map { words($0) }.filter { seen.insert($0).inserted }.prefix(30))
    }
    static func cover(_ value: Any?) -> String? {
        let text = words(value)
        guard text.hasPrefix("https://"), let url = URL(string: text), url.host?.isEmpty == false, url.user == nil else { return nil }
        return text
    }

    static func grouped(_ list: [Row], _ key: (Row) -> String) -> [String: [Row]] { Dictionary(grouping: list, by: key) }

    static func json(_ data: Data?) throws -> Any? {
        guard var data else { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = Data(data.dropFirst(3)) }
        guard let value = try? JSONSerialization.jsonObject(with: data) else { throw ImportProblem.damaged }
        return value
    }
}
