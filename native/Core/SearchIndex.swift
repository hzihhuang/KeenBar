import Foundation

/// Precompute transliterations while discovering apps, outside the search field's key handler.
struct SearchIndex: Equatable {
    struct Query {
        let text: String
        let letters: [Character]

        init(_ input: String) {
            text = SearchIndex.fold(input)
            letters = Array(text)
        }
    }

    private let titles: [String]
    private let phonetic: [String]
    private let initials: [String]
    private let aliases: [String]

    private static func fold(_ value: String) -> String {
        let lower = value.folding(options: [.diacriticInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let compact = lower.filter { $0.isLetter || $0.isNumber }
        return compact.isEmpty ? lower : compact
    }

    init(_ names: [String], aliases: [String] = []) {
        var romanized = Set<String>()
        var abbreviations = Set<String>()
        for name in Set(names) {
            let chinese = name.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
            let latin = chinese ? name.applyingTransform(.mandarinToLatin, reverse: false) ?? name : name
            if chinese { romanized.insert(Self.fold(latin)) }
            let words = latin.split { !$0.isLetter && !$0.isNumber }
            if words.count > 1 { abbreviations.insert(Self.fold(String(words.compactMap(\.first)))) }
            let caps = latin.filter(\.isUppercase)
            if caps.count > 1 { abbreviations.insert(Self.fold(caps)) }
        }
        titles = names.map(Self.fold)
        phonetic = romanized.sorted()
        initials = abbreviations.sorted()
        self.aliases = aliases.map(Self.fold)
    }

    func score(_ query: Query) -> Int? {
        let text = query.text
        var best = 0
        func match(_ candidate: String, weight: Int, fuzzy: Bool) {
            if candidate == text {
                best = max(best, weight)
            } else if candidate.hasPrefix(text) {
                best = max(best, weight - 150)
            } else if candidate.contains(text) {
                best = max(best, weight - 310)
            } else if fuzzy, best < 480, query.letters.count >= 2 {
                var next = 0, first = 0
                for (position, character) in candidate.enumerated() where character == query.letters[next] {
                    if next == 0 { first = position }
                    next += 1
                    if next == query.letters.count {
                        let gaps = position + 1 - first - next
                        best = max(best, 475 - min(200, gaps * 7 + first * 3))
                        break
                    }
                }
                if next < query.letters.count, query.letters.count >= 4, query.letters.count <= 64,
                   Self.oneEditAway(query.letters, Array(candidate)) { best = max(best, 410) }
            }
        }
        for name in titles { match(name, weight: 1000, fuzzy: true) }
        for name in phonetic { match(name, weight: 960, fuzzy: true) }
        for name in initials { match(name, weight: 930, fuzzy: false) }
        for name in aliases { match(name, weight: 850, fuzzy: false) }
        return best > 0 ? best : nil
    }

    private static func oneEditAway(_ a: [Character], _ b: [Character]) -> Bool {
        guard abs(a.count - b.count) <= 1 else { return false }
        let i = zip(a, b).prefix(while: { $0 == $1 }).count
        guard i < min(a.count, b.count) else { return true }
        if a.count > b.count { return a[(i + 1)...].elementsEqual(b[i...]) }
        if a.count < b.count { return a[i...].elementsEqual(b[(i + 1)...]) }
        if a[(i + 1)...].elementsEqual(b[(i + 1)...]) { return true }
        return i + 1 < a.count && a[i] == b[i + 1] && a[i + 1] == b[i]
            && a[(i + 2)...].elementsEqual(b[(i + 2)...])
    }
}
