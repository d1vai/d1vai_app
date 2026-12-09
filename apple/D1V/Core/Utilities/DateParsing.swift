import Foundation

/// Parses the timestamp formats the backend emits (ISO 8601 with or without zone / fractional seconds).
public enum DateParsing {
    private static let lock = NSLock()

    private static let isoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let naive: [DateFormatter] = ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss"].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = $0
        return f
    }

    public static func parse(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let date = isoFraction.date(from: raw) ?? iso.date(from: raw) { return date }
        for formatter in naive {
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }

    /// A date in the zone-less UTC form the backend stores and takes back as a cursor
    /// (`2026-06-16T08:03:43`). It rejects zoned timestamps there.
    public static func serverTimestamp(_ date: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return naive[1].string(from: date)
    }
}
