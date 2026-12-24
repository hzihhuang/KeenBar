import Foundation

struct Calculation {
    let source: String
    let value: String
    var targets = [String]()
    var unit: String?
}

enum Calculator {
    private static let conversion = try! NSRegularExpression(
        pattern:
            #"^([+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:e[+-]?[0-9]+)?)\s*([a-z]+?)(?:\s*(?:to|转为?|→|->)\s*([a-z]+)(?:\s*(?:@|at\s+)\s*([+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:e[+-]?[0-9]+)?)\s*px)?)?$"#
    )
    private static let units = ["px", "rem", "em", "vw", "vh"]

    static func calculate(
        _ input: String, bases: [String: Double] = [:], disabled: Set<String> = [], target: String? = nil
    ) -> Calculation? {
        guard input.utf16.count <= 160 else { return nil }
        let expression = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "％", with: "%")
        if let extended = extended(expression, disabled: disabled) {
            return Calculation(source: input, value: extended)
        }
        if !disabled.contains("units"),
            let match = conversion.firstMatch(in: expression, range: NSRange(expression.startIndex..., in: expression))
        {
            func group(_ i: Int) -> String? { Range(match.range(at: i), in: expression).map { String(expression[$0]) } }
            guard let from = group(2), let amount = Double(group(1) ?? ""), amount.isFinite else { return nil }
            let initial = group(3) ?? (from == "px" ? "rem" : "px")
            var sizes: [String: Double] = [
                "px": 1, "rem": bases["rem"] ?? 16, "em": bases["em"] ?? 16,
                "vw": (bases["viewportWidth"] ?? 1440) / 100, "vh": (bases["viewportHeight"] ?? 900) / 100,
            ]
            guard sizes[from] != nil, sizes[initial] != nil else { return nil }
            if let basis = group(4).flatMap(Double.init) {
                guard basis.isFinite, basis > 0, (from == "px") != (initial == "px") else { return nil }
                let unit = from == "px" ? initial : from
                sizes[unit] = ["vw", "vh"].contains(unit) ? basis / 100 : basis
            }
            let available = units.filter {
                ($0 != from || $0 == initial) && (amount * (sizes[from]! / sizes[$0]!)).isFinite
            }
            guard available.contains(initial) else { return nil }
            let unit = target.flatMap { available.contains($0) ? $0 : nil } ?? initial
            return Calculation(
                source: format(amount) + from, value: format(amount * (sizes[from]! / sizes[unit]!)) + unit,
                targets: available, unit: unit)
        }
        guard !disabled.contains("arithmetic") else { return nil }
        var parser = Arithmetic(tokens: Array(expression))
        guard let result = parser.sum(), parser.finished, parser.hasOperation, result.isFinite else { return nil }
        return Calculation(source: input, value: format(result))
    }

    private static func extended(_ input: String, disabled: Set<String>) -> String? {
        let text = input.filter { !$0.isWhitespace }
        if !disabled.contains("units") {
            let sizes = ["b", "kb", "mb", "gb", "tb", "pb"]
            if let m = text.wholeMatch(of: #/^(\d+(?:\.\d+)?)([kmgtp]?b)(?:to|转为?|→|->)?([kmgtp]?b)?$/#),
               let amount = Double(m.1), let from = sizes.firstIndex(of: String(m.2)) {
                let to = m.3.flatMap { sizes.firstIndex(of: String($0)) }
                    ?? (amount >= 1024 ? min(5, from + 1) : max(0, from - 1))
                let value = amount * pow(1024, Double(from - to))
                if value.isFinite { return format(value) + sizes[to].uppercased() }
            }
            if let m = text.wholeMatch(of: #/^(?:(\d+(?:\.\d+)?)(?:h|小时))?(?:(\d+(?:\.\d+)?)(?:m|分钟))?(?:(\d+(?:\.\d+)?)(?:s|秒))?$/#), !text.isEmpty {
                let hours = Double(m.1 ?? "0") ?? 0
                let minutes = Double(m.2 ?? "0") ?? 0
                let value = hours * 3600 + minutes * 60 + (Double(m.3 ?? "0") ?? 0)
                if value.isFinite { return format(value) + (AppLanguage.current == .english ? "s" : "秒") }
            }
        }
        guard !disabled.contains("arithmetic") else { return nil }
        if let m = text.wholeMatch(of: #/^0([xbo])([0-9a-f]+)$/#) {
            return UInt64(m.2, radix: m.1 == "x" ? 16 : m.1 == "b" ? 2 : 8).map { String($0) }
        }
        if let m = text.wholeMatch(of: #/^(\d+(?:\.\d+)?)打(\d+(?:\.\d+)?)折$/#),
           let price = Double(m.1), var rate = Double(m.2) {
            if rate > 10, rate < 100 { rate /= 10 }
            guard rate <= 10 else { return nil }
            return format(price * rate / 10)
        }
        guard let m = text.wholeMatch(of: #/^(今天|today|[0-9]{4}-\d\d-\d\d)([+-])(今天|today|[0-9]{4}-\d\d-\d\d|\d+(?:天|d))$/#) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = formatter.timeZone
        let today = calendar.startOfDay(for: Date())
        func day(_ value: Substring) -> Date? {
            value == "今天" || value == "today" ? today : formatter.date(from: String(value))
        }
        guard let start = day(m.1) else { return nil }
        if m.3.hasSuffix("天") || m.3.hasSuffix("d"), let count = Int(m.3.dropLast()), count <= 365000,
           let date = calendar.date(byAdding: .day, value: m.2 == "-" ? -count : count, to: start) {
            return formatter.string(from: date)
        }
        guard m.2 == "-", let end = day(m.3), let days = calendar.dateComponents([.day], from: end, to: start).day else { return nil }
        return String(days) + (AppLanguage.current == .english ? "d" : "天")
    }

    private static func format(_ value: Double) -> String {
        if value == 0 { return "0" }
        if abs(value) <= 9_007_199_254_740_991 && value.rounded() == value { return String(Int64(value)) }
        let rounded = Double(String(format: "%.15g", value)) ?? value
        let parts = String(rounded).split(separator: "e")
        let mantissa = parts[0].hasSuffix(".0") ? String(parts[0].dropLast(2)) : String(parts[0])
        guard parts.count == 2, let power = Int(parts[1]) else { return mantissa }
        if power < -6 || power >= 21 { return mantissa + "e" + (power >= 0 ? "+" : "") + String(power) }
        let digits = mantissa.filter(\.isNumber)
        let sign = rounded < 0 ? "-" : ""
        if power < 0 { return sign + "0." + String(repeating: "0", count: -power - 1) + digits }
        if digits.count <= power + 1 { return sign + digits + String(repeating: "0", count: power + 1 - digits.count) }
        return sign + digits.prefix(power + 1) + "." + digits.dropFirst(power + 1)
    }

    private struct Arithmetic {
        let tokens: [Character]
        var position = 0
        var hasOperation = false
        var finished: Bool { tokens[position...].allSatisfy(\.isWhitespace) }
        mutating func eat(_ chars: String) -> Bool {
            while position < tokens.count && tokens[position].isWhitespace { position += 1 }
            guard position < tokens.count, chars.contains(tokens[position]) else { return false }
            position += 1
            return true
        }
        mutating func factor() -> Double? {
            if eat("+") { return factor() }
            if eat("-") { return factor().map { -$0 } }
            guard var value = primary() else { return nil }
            if eat("^") {
                guard let power = factor() else { return nil }
                value = pow(value, power)
                hasOperation = true
            }
            if position < tokens.count, tokens[position] == "%" {
                let tail = tokens[(position + 1)...].drop(while: \.isWhitespace)
                if tail.first.map({ ")*×✕/÷".contains($0) }) ?? true {
                    position += 1
                    value /= 100
                    hasOperation = true
                }
            }
            return value.isFinite ? value : nil
        }
        mutating func primary() -> Double? {
            if tokens[position...].starts(with: "sqrt") {
                position += 4
                guard eat("("), let value = sum(), value >= 0, eat(")") else { return nil }
                hasOperation = true
                return value.squareRoot()
            }
            if eat("(") {
                let value = sum()
                return eat(")") ? value : nil
            }
            let start = position
            var point = false
            while position < tokens.count {
                let token = tokens[position]
                if token == "." && !point { point = true } else if !token.isNumber { break }
                position += 1
            }
            return Double(String(tokens[start..<position]))
        }
        mutating func product() -> Double? {
            guard var value = factor() else { return nil }
            while eat("*×✕/÷%") {
                let operation = tokens[position - 1]
                guard let next = factor() else { return nil }
                switch operation {
                case "/", "÷":
                    guard next != 0 else { return nil }
                    value /= next
                case "%":
                    guard next != 0 else { return nil }
                    value = value.truncatingRemainder(dividingBy: next)
                default:
                    value *= next
                }
                hasOperation = true
            }
            return value
        }
        mutating func sum() -> Double? {
            guard var value = product() else { return nil }
            while eat("+-") {
                let minus = tokens[position - 1] == "-"
                guard let next = product() else { return nil }
                value += minus ? -next : next
                hasOperation = true
            }
            return value
        }
    }
}
