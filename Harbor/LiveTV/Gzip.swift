import Foundation
import zlib

/// Minimal gzip / zlib inflate on top of the system zlib. `15 + 32` window bits auto-detects either header.
enum Gzip {
    struct InflateError: Error { var code: Int32 }

    static func isGzipped(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    static func isGzippedFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 2) else { return false }
        return isGzipped(head)
    }

    /// Inflates in memory, up to `limit`.
    static func inflate(_ data: Data, limit: Int = .max) throws -> Data {
        var out = Data()
        try run(feed: { offset, max in
            guard offset < data.count else { return nil }
            let end = min(offset + max, data.count)
            return data.subdata(in: (data.startIndex + offset)..<(data.startIndex + end))
        }, sink: {
            guard $0.count <= limit - out.count else { throw InflateError(code: Z_BUF_ERROR) }
            out.append($0)
        })
        return out
    }

    /// Inflates file to file in fixed-size chunks, so a 300 MB guide never sits in memory.
    static func inflateFile(at source: URL, to destination: URL) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        try run(feed: { _, max in
            let chunk = try input.read(upToCount: max)
            return (chunk?.isEmpty ?? true) ? nil : chunk
        }, sink: { try output.write(contentsOf: $0) })
    }

    private static let chunkSize = 1 << 18

    private static func run(feed: (_ offset: Int, _ max: Int) throws -> Data?, sink: (Data) throws -> Void) throws {
        var stream = z_stream()
        var status = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw InflateError(code: status) }
        defer { inflateEnd(&stream) }

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var offset = 0
        var finished = false
        var producedAny = false
        var membersDone = 0
        while let chunk = try feed(offset, chunkSize) {
            offset += chunk.count
            var failure: Error?
            chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return }
                stream.next_in = UnsafeMutablePointer(mutating: base)
                stream.avail_in = uInt(raw.count)
                repeat {
                    if finished {
                        // Concatenated gzip members: start the next one.
                        guard stream.avail_in > 0, inflateReset(&stream) == Z_OK else { stream.avail_in = 0; return }
                        finished = false
                    }
                    let produced: Int = buffer.withUnsafeMutableBufferPointer { out in
                        stream.next_out = out.baseAddress
                        stream.avail_out = uInt(out.count)
                        status = zlib.inflate(&stream, Z_NO_FLUSH)
                        return out.count - Int(stream.avail_out)
                    }
                    if status == Z_STREAM_END { finished = true; membersDone += 1 }
                    else if status != Z_OK && status != Z_BUF_ERROR {
                        // Trailing garbage after a complete member is harmless; anything else is a real error.
                        if membersDone == 0 { failure = InflateError(code: status) }
                        stream.avail_in = 0
                        return
                    }
                    if produced > 0 {
                        producedAny = true
                        do { try sink(Data(buffer[0..<produced])) } catch { failure = error; stream.avail_in = 0; return }
                    }
                    if status == Z_BUF_ERROR && produced == 0 { return }
                } while stream.avail_in > 0 || stream.avail_out == 0
            }
            if let failure { throw failure }
        }
        if !producedAny && offset > 0 { throw InflateError(code: Z_DATA_ERROR) }
    }
}
