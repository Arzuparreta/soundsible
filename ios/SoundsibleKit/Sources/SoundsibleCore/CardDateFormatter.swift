import Foundation

public enum CardDateFormatter {
    public static func parse(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let isoFraction = ISO8601DateFormatter()
        isoFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFraction.date(from: raw) { return date }

        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        if let date = isoPlain.date(from: raw) { return date }

        let utcSpace = DateFormatter()
        utcSpace.locale = Locale(identifier: "en_US_POSIX")
        utcSpace.timeZone = TimeZone(secondsFromGMT: 0)
        for pattern in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "yyyy-MM", "yyyy"] {
            utcSpace.dateFormat = pattern
            if let date = utcSpace.date(from: raw) { return date }
        }
        return nil
    }

    public static func formatDate(_ raw: String?, locale: Locale = .current) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ""
        }
        if raw.count == 4, raw.allSatisfy(\.isNumber) { return raw }
        guard let date = parse(raw) else { return raw }
        let formatter = DateFormatter()
        formatter.locale = locale
        if raw.count == 7 {
            formatter.setLocalizedDateFormatFromTemplate("yMMM")
        } else {
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
        }
        return formatter.string(from: date)
    }

    public static func formatRelative(_ raw: String?, relativeTo now: Date = .now, locale: Locale = .current) -> String {
        guard let date = parse(raw) else { return raw ?? "" }
#if canImport(Darwin)
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
#else
        return date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated).locale(locale))
#endif
    }
}
