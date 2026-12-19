import Foundation

/// The fields of one protobuf message, read without knowing what it describes.
struct ProtobufMessage {
    private enum Value { case number(Double), block(Range<Int>) }
    private let bytes: [UInt8]
    private var fields: [(field: Int, value: Value)] = []

    init(_ data: Data) throws { try self.init([UInt8](data), nil) }

    private init(_ bytes: [UInt8], _ part: Range<Int>?) throws {
        self.bytes = bytes
        let part = part ?? 0..<bytes.count
        var at = part.lowerBound
        while at < part.upperBound {
            let tag = try Self.varint(bytes, &at, part.upperBound)
            guard tag >> 3 > 0, tag >> 3 < 1 << 29 else { throw ImportProblem.damaged }
            let field = Int(tag >> 3), left = part.upperBound
            switch tag & 7 {
            case 0: fields.append((field, .number(Double(try Self.varint(bytes, &at, left)))))
            case 1, 5:
                let size = tag & 7 == 1 ? 8 : 4
                guard size <= left - at else { throw ImportProblem.damaged }
                let raw = (0..<size).reduce(UInt64(0)) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) }
                fields.append((field, .number(size == 8 ? Double(bitPattern: raw) : Double(Float(bitPattern: UInt32(raw))))))
                at += size
            case 2:
                let size = try Self.varint(bytes, &at, left)
                guard size <= UInt64(left - at) else { throw ImportProblem.damaged }
                fields.append((field, .block(at..<(at + Int(size)))))
                at += Int(size)
            default: throw ImportProblem.damaged
            }
        }
    }

    private static func varint(_ bytes: [UInt8], _ at: inout Int, _ end: Int) throws -> UInt64 {
        var value: UInt64 = 0
        for step in 0..<10 {
            guard at < end else { break }
            let byte = bytes[at]
            at += 1
            value |= UInt64(byte & 127) << UInt64(7 * step)
            if byte < 128 { return value }
        }
        throw ImportProblem.damaged
    }

    private func blocks(_ field: Int) -> [Range<Int>] {
        fields.compactMap { if $0.field == field, case .block(let range) = $0.value { range } else { nil } }
    }
    private func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    /// The last value counts, as protobuf has it.
    func number(_ field: Int) -> Double? {
        if case .number(let n)? = fields.last(where: { $0.field == field })?.value { n } else { nil }
    }
    func text(_ field: Int) -> String {
        if case .block(let range)? = fields.last(where: { $0.field == field })?.value { text(range) } else { "" }
    }
    func texts(_ field: Int) -> [String] { blocks(field).map(text) }
    func messages(_ field: Int) throws -> [ProtobufMessage] { try blocks(field).map { try ProtobufMessage(bytes, $0) } }

    /// Whole numbers, whether written one by one or packed together.
    func numbers(_ field: Int) throws -> [Double] {
        try fields.filter { $0.field == field }.flatMap { one -> [Double] in
            switch one.value {
            case .number(let n): return [n]
            case .block(let range):
                var at = range.lowerBound, out: [Double] = []
                while at < range.upperBound { out.append(Double(try Self.varint(bytes, &at, range.upperBound))) }
                return out
            }
        }
    }
}
