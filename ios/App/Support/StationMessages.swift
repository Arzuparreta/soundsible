import Foundation
import SoundsibleContract

nonisolated enum StationMessages {
    private static let placeholderRegex = try! NSRegularExpression(pattern: "%(\\d+)\\$@")

    static func text(_ message: Message) -> String {
        let key = "\(message.catalogue).\(message.key)"
        let value = Bundle.main.localizedString(forKey: key, value: nil, table: "Station")
        guard value != key else { return "" }
        return format(value, params: message.params)
    }

    static func shell(_ key: String, params: [String: String] = [:]) -> String {
        localized("shell.\(key)", params: params)
    }

    static func main(_ key: String, params: [String: String] = [:]) -> String {
        localized("main.\(key)", params: params)
    }

    static func native(_ key: String, params: [String: String] = [:]) -> String {
        localized("native.\(key)", params: params)
    }

    static func localized(_ fullKey: String, params: [String: String] = [:]) -> String {
        let value = Bundle.main.localizedString(forKey: fullKey, value: nil, table: "Station")
        guard !params.isEmpty else { return value }
        return format(value, params: params)
    }

    /// Substitute `%1$@`, `%2$@`, ... in one left-to-right pass so runtime values
    /// containing placeholder tokens are never re-expanded.
    static func format(_ template: String, params: [String: String]) -> String {
        guard !params.isEmpty else { return template }
        let ordered = params.sorted(by: { $0.key < $1.key }).map(\.value)
        let fullRange = NSRange(template.startIndex..<template.endIndex, in: template)
        let matches = placeholderRegex.matches(in: template, range: fullRange)
        guard !matches.isEmpty else { return template }

        var output = ""
        var cursor = template.startIndex
        for match in matches {
            guard let wholeRange = Range(match.range, in: template),
                  let indexRange = Range(match.range(at: 1), in: template),
                  let index = Int(template[indexRange]),
                  index >= 1, index <= ordered.count else {
                continue
            }
            output.append(contentsOf: template[cursor..<wholeRange.lowerBound])
            output.append(ordered[index - 1])
            cursor = wholeRange.upperBound
        }
        output.append(contentsOf: template[cursor..<template.endIndex])
        return output
    }
}
