import Foundation

/// Finds emails, phone numbers and payment card numbers in recognised text (used to blur them in the editor).
public enum SensitiveText {
    public enum Kind: String, Sendable { case email, phone, card }

    public struct Match: Sendable, Equatable {
        public let range: Range<String.Index>
        public let kind: Kind
    }

    private static let emailRE = try! NSRegularExpression(pattern: "[A-Za-z0-9._%+\\-]+@[A-Za-z0-9\\-]+(?:\\.[A-Za-z0-9\\-]+)*\\.[A-Za-z]{2,}")
    private static let cardRE = try! NSRegularExpression(pattern: "(?<![\\d])\\d(?:[ \\-]?\\d){12,18}(?![\\d])")
    // +380 50 123 45 67, 050 123 45 67, (050) 123-45-67: starts with + or 0, so dates and amounts stay clear.
    private static let phoneRE = try! NSRegularExpression(pattern: "(?<![\\d\\w])(?:\\+\\d|\\(?0\\d)[\\d \\-().]{7,}\\d(?![\\d])")

    public static func matches(in text: String) -> [Match] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var found: [Match] = []
        func add(_ r: NSRange, _ kind: Kind) {
            guard let range = Range(r, in: text) else { return }
            if found.contains(where: { $0.range.overlaps(range) }) { return }
            found.append(Match(range: range, kind: kind))
        }
        for m in emailRE.matches(in: text, range: full) { add(m.range, .email) }
        for m in cardRE.matches(in: text, range: full) {
            let digits = ns.substring(with: m.range).filter(\.isNumber)
            if luhn(digits) { add(m.range, .card) }
        }
        for m in phoneRE.matches(in: text, range: full) {
            let digits = ns.substring(with: m.range).filter(\.isNumber)
            if (10...15).contains(digits.count) { add(m.range, .phone) }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    public static func luhn(_ digits: String) -> Bool {
        let nums = digits.compactMap { $0.wholeNumberValue }
        guard nums.count >= 13, nums.count == digits.count else { return false }
        var sum = 0
        for (i, d) in nums.reversed().enumerated() {
            if i % 2 == 1 { let x = d * 2; sum += x > 9 ? x - 9 : x } else { sum += d }
        }
        return sum % 10 == 0
    }
}
