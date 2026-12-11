import Foundation
import SoundsibleContract

nonisolated enum StationMessages {
    static func text(_ message: Message) -> String {
        let key = "\(message.catalogue).\(message.key)"
        let value = Bundle.main.localizedString(forKey: key, value: nil, table: "Station")
        guard value != key else { return "" }
        return message.params.sorted(by: { $0.key < $1.key }).enumerated().reduce(value) { result, param in
            result.replacingOccurrences(of: "%\(param.offset + 1)$@", with: param.element.value)
        }
    }

    static func shell(_ key: String) -> String {
        Bundle.main.localizedString(forKey: "shell.\(key)", value: nil, table: "Station")
    }

    static func main(_ key: String) -> String {
        Bundle.main.localizedString(forKey: "main.\(key)", value: nil, table: "Station")
    }
}
