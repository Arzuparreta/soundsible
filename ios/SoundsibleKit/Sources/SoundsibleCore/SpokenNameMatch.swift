import Foundation

/// Finds the collection entry a spoken name refers to.
///
/// Siri hands over what it heard, not what the library calls it: no accents,
/// different punctuation, a word missing or an article added ("the Beatles",
/// "el disco Abbey Road"). The rules here rank a list of named entries for
/// that phrase. They fold text the way the library filter does
/// (`CollectionSearchPolicy.normalize`), so a name the library finds by typing
/// is also found by voice.
public enum SpokenNameMatch {
    public struct Candidate<ID: Hashable & Sendable>: Sendable {
        public let id: ID
        public let name: String
        /// A secondary name the phrase may also carry, such as an album's artist.
        public let detail: String?

        public init(id: ID, name: String, detail: String? = nil) {
            self.id = id
            self.name = name
            self.detail = detail
        }
    }

    /// The candidates the phrase plausibly names, best first.
    ///
    /// An exact name wins over a prefix, a prefix over a contained name, and a
    /// contained name over shared words. Equal scores keep the shorter name,
    /// then the order the candidates arrived in. Names that share fewer than
    /// half of the phrase's words are left out.
    public static func rank<ID>(_ phrase: String, in candidates: [Candidate<ID>], limit: Int = 10) -> [ID] {
        let query = fold(phrase)
        guard !query.isEmpty, limit > 0 else { return [] }
        let queryWords = words(query)
        var scored: [(id: ID, score: Int, length: Int, order: Int)] = []
        for (order, candidate) in candidates.enumerated() {
            let name = fold(candidate.name)
            guard !name.isEmpty else { continue }
            let detail = candidate.detail.map(fold) ?? ""
            let score = score(query: query, queryWords: queryWords, name: name, detail: detail)
            if score > 0 {
                scored.append((candidate.id, score, name.count, order))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.length != rhs.length { return lhs.length < rhs.length }
            return lhs.order < rhs.order
        }
        return scored.prefix(limit).map(\.id)
    }

    /// The single best candidate, if any plausibly matches.
    public static func best<ID>(_ phrase: String, in candidates: [Candidate<ID>]) -> ID? {
        rank(phrase, in: candidates, limit: 1).first
    }

    /// Library folding, with punctuation treated as a space so "AC/DC" and
    /// "AC DC" or "Guns N' Roses" and "Guns N Roses" meet.
    static func fold(_ value: String) -> String {
        let normalized = CollectionSearchPolicy.normalize(value)
        let spaced = String(normalized.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        })
        return spaced.split(separator: " ").joined(separator: " ")
    }

    private static func words(_ folded: String) -> [Substring] {
        folded.split(separator: " ")
    }

    private static func score(query: String, queryWords: [Substring], name: String, detail: String) -> Int {
        if name == query { return 1000 }
        if !detail.isEmpty {
            // "abbey road the beatles" or "the beatles abbey road".
            if query == "\(name) \(detail)" || query == "\(detail) \(name)" { return 950 }
        }
        if name.hasPrefix(query + " ") || query.hasPrefix(name + " ") { return 800 }
        if containsWords(name, query) || containsWords(query, name) { return 600 }

        let nameWords = Set(words(name))
        let detailWords = Set(words(detail))
        let shared = queryWords.filter { nameWords.contains($0) }.count
        let total = queryWords.count
        guard total > 0, shared * 2 >= total, shared > 0 else { return 0 }
        let extras = queryWords.filter { !nameWords.contains($0) && detailWords.contains($0) }.count
        // Up to 400 for words of the name, a little more for words of the detail.
        return shared * 400 / total + extras * 50
    }

    /// Whether `haystack` contains `needle` on word boundaries.
    private static func containsWords(_ haystack: String, _ needle: String) -> Bool {
        " \(haystack) ".contains(" \(needle) ")
    }
}
