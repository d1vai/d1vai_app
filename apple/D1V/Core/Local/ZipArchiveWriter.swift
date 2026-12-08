import Compression
import Foundation
import zlib

/// Builds a ZIP archive in memory (deflate, no ZIP64: entries and the archive stay under 4 GB).
public struct ZipArchiveWriter {
    private struct Entry {
        let name: Data
        let crc: UInt32
        let compressedSize: UInt32
        let size: UInt32
        let method: UInt16
        let offset: UInt32
        let time: UInt16
        let date: UInt16
    }

    public private(set) var data = Data()
    private var entries: [Entry] = []

    public init() {}

    public var entryCount: Int { entries.count }

    /// Adds a file. `path` uses `/` separators and is relative to the archive root.
    public mutating func addFile(path: String, contents: Data, modified: Date = Date()) {
        let name = Data(path.utf8)
        let crc = contents.withUnsafeBytes { buffer -> UInt32 in
            UInt32(truncatingIfNeeded: crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
        }
        let deflated = ZipArchiveWriter.deflate(contents)
        let body = deflated ?? contents
        let (time, date) = ZipArchiveWriter.dosDateTime(modified)
        let entry = Entry(name: name, crc: crc, compressedSize: UInt32(body.count), size: UInt32(contents.count),
                          method: deflated == nil ? 0 : 8, offset: UInt32(data.count), time: time, date: date)

        append32(0x0403_4B50)
        append16(20)          // version needed
        append16(0x0800)      // UTF-8 names
        append16(entry.method)
        append16(time)
        append16(date)
        append32(crc)
        append32(entry.compressedSize)
        append32(entry.size)
        append16(UInt16(name.count))
        append16(0)
        data.append(name)
        data.append(body)
        entries.append(entry)
    }

    /// Writes the central directory and returns the finished archive.
    public mutating func finish() -> Data {
        let start = UInt32(data.count)
        for entry in entries {
            append32(0x0201_4B50)
            append16(0x031E)  // made by: Unix, 3.0
            append16(20)
            append16(0x0800)
            append16(entry.method)
            append16(entry.time)
            append16(entry.date)
            append32(entry.crc)
            append32(entry.compressedSize)
            append32(entry.size)
            append16(UInt16(entry.name.count))
            append16(0)
            append16(0)
            append16(0)
            append16(0)
            append32(UInt32(0o100644) << 16)
            append32(entry.offset)
            data.append(entry.name)
        }
        let size = UInt32(data.count) - start
        append32(0x0605_4B50)
        append16(0)
        append16(0)
        append16(UInt16(truncatingIfNeeded: entries.count))
        append16(UInt16(truncatingIfNeeded: entries.count))
        append32(size)
        append32(start)
        append16(0)
        return data
    }

    private mutating func append16(_ value: UInt16) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private mutating func append32(_ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    /// Raw DEFLATE, or nil when compression does not make the data smaller.
    private static func deflate(_ input: Data) -> Data? {
        guard input.count > 64 else { return nil }
        var output = Data(count: input.count)
        let written = output.withUnsafeMutableBytes { destination -> Int in
            input.withUnsafeBytes { source -> Int in
                guard let dst = destination.bindMemory(to: UInt8.self).baseAddress,
                      let src = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dst, destination.count, src, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written < input.count else { return nil }
        output.removeSubrange(written...)
        return output
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, parts.year ?? 1980))
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let day = UInt16((year - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, day)
    }
}
