import Foundation

/// The length and symbols the person last picked a suggested password with (`PasswordsController`'s controls).
public struct StrongPasswordChoice: Equatable, Sendable {
  /// The lengths the slider has where a site doesn't say otherwise.
  public static let lengths = 12...28
  public static let standard = StrongPasswordChoice()
  public var length: Int
  public var symbols: Bool

  public init(length: Int = SuggestedPassword.length, symbols: Bool = true) {
    self.length = min(max(length, Self.lengths.lowerBound), Self.lengths.upperBound)
    self.symbols = symbols
  }
}

/// A strong password for a site's new-password box (`PasswordsController`'s "Use a strong password"), made to the box's
/// own rules. The default is three groups of six letters that can be read and typed (`kofzyw-2Hdqam-tirnex`): lower
/// case, one capital, one digit, two hyphens, 20 characters, 71 bits. A longer one has longer or more groups; a shorter
/// one is drawn at random, to be as strong. A site whose rules it doesn't meet gets one drawn at random from what the
/// site allows, or none: never one under 12 characters or 60 bits.
public enum SuggestedPassword {
  public static let length = 20
  static let minimumLength = 12
  static let maximumLength = 64
  static let minimumBits = 60.0
  private static let consonants = Array("bcdfghjkmnpqrstvwxz")
  private static let vowels = Array("aeiouy")
  private static let letters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
  /// Symbols sites take most often.
  public static let symbols = Set("-_.!@#$%&*+=?")

  /// What a box's rules leave of the choice of symbols.
  public enum SymbolsRule: Sendable { case free, refused, needed }

  static func symbolsRule(for rules: NewPasswordRules) -> SymbolsRule {
    if rules.required.contains(where: { $0.isDisjoint(with: letters) }) { return .needed }
    return rules.allowed.isDisjoint(with: symbols) ? .refused : .free
  }

  /// The lengths a password for `rules` can have and be strong. Nil: none.
  static func lengths(for rules: NewPasswordRules, symbols: Bool) -> ClosedRange<Int>? {
    let kinds = rules.allowed.intersection(symbols ? letters.union(Self.symbols) : letters).count
    guard kinds > 1 else { return nil }
    let strong = Int((minimumBits / log2(Double(kinds))).rounded(.up))
    let shortest = max(rules.minLength, StrongPasswordChoice.lengths.lowerBound, strong)
    let longest = min(rules.maxLength ?? .max, maximumLength, max(StrongPasswordChoice.lengths.upperBound, shortest))
    return shortest <= longest ? shortest...longest : nil
  }

  static func hasSymbols(_ password: String) -> Bool { !password.allSatisfy(letters.contains) }

  public static func make(for rules: NewPasswordRules, length: Int = length, symbols: Bool = true, exact: Bool = false,
                          limit: TimeInterval = 0.1) -> String? {
    var rng = SystemRandomNumberGenerator()
    return make(for: rules, length: length, symbols: symbols, exact: exact, limit: limit, using: &rng)
  }

  /// This thread's processor time: a page is held to the work it causes, not to how busy the Mac is.
  static func workDone() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000 }

  /// `symbols` false: letters and digits alone ("Use one without symbols"). `exact`: the person set `length` and
  /// `symbols`, so one of another length or, with `symbols`, without any isn't it. Nil when the rules can't be met, or
  /// trying the page's `pattern` has taken `limit` of processor time.
  public static func make<R: RandomNumberGenerator>(for rules: NewPasswordRules, length: Int = length, symbols: Bool = true,
                                                    exact: Bool = false, limit: TimeInterval = 0.1, using rng: inout R) -> String? {
    let end = workDone() + limit
    let matcher = rules.pattern.flatMap(PatternCheck.init)
    var styles: [(inout R) -> String?] = []
    // Shorter than the default, one that reads would be weak.
    let reads = length >= Self.length, needsSymbol = symbols && exact
    if symbols, reads { styles.append { styled(length, using: &$0) } }
    if !needsSymbol, reads { styles.append { plain(length, using: &$0) } }
    if symbols { styles.append { random(rules, length, from: letters.union(Self.symbols), withSymbol: exact, using: &$0) } }
    if !needsSymbol { styles.append { random(rules, length, from: letters, using: &$0) } }
    for style in styles {
      // A draw can miss a rule by chance (two of the same letter in a row): a few more, then the next style. The page's
      // `pattern` costs more, so it sees only what passed the rest.
      var patternTries = 0
      for _ in 0..<200 where patternTries < 10 {
        guard let password = style(&rng) else { break }
        guard rules.accepts(password), !exact || password.count == length else { continue }
        guard let matcher else { return password }
        guard workDone() < end else { return nil }
        patternTries += 1
        if matcher.accepts(password, until: end) { return password }
      }
    }
    return nil
  }

  /// Consonant-vowel-consonant syllables in even groups of about six, a digit in place of a letter at a group's end, and
  /// a capital.
  private static func styled<R: RandomNumberGenerator>(_ length: Int, using rng: inout R) -> String {
    let groups = Int((Double(length + 1) / 7).rounded()), count = length - (groups - 1)
    var ranges: [Range<Int>] = []
    for group in 0..<groups {
      let start = ranges.last?.upperBound ?? 0
      ranges.append(start..<start + count / groups + (group < count % groups ? 1 : 0))
    }
    let characters = syllables(count, digitAt: ranges.flatMap { [$0.lowerBound, $0.upperBound - 1] }, using: &rng)
    return ranges.map { String(characters[$0]) }.joined(separator: "-")
  }

  /// The same without hyphens, as long.
  private static func plain<R: RandomNumberGenerator>(_ length: Int, using rng: inout R) -> String {
    String(syllables(length, digitAt: [0, 5, 6, 11, 12, 17], using: &rng))
  }

  private static func syllables<R: RandomNumberGenerator>(_ count: Int, digitAt ends: [Int], using rng: inout R) -> [Character] {
    var characters: [Character] = []
    while characters.count < count {
      characters += [consonants.randomElement(using: &rng)!, vowels.randomElement(using: &rng)!, consonants.randomElement(using: &rng)!]
    }
    characters.removeLast(characters.count - count)
    let digit = ends.randomElement(using: &rng)!
    characters[digit] = Character(String(Int.random(in: 0...9, using: &rng)))
    let capital = characters.indices.filter { $0 != digit }.randomElement(using: &rng)!
    characters[capital] = Character(characters[capital].uppercased())
    return characters
  }

  private static func random<R: RandomNumberGenerator>(_ rules: NewPasswordRules, _ length: Int, from pool: Set<Character>,
                                                       withSymbol: Bool = false, using rng: inout R) -> String? {
    let shortest = max(rules.minLength, minimumLength), longest = min(rules.maxLength ?? maximumLength, maximumLength)
    guard shortest <= longest else { return nil }
    let count = min(max(length, shortest), longest)
    // Sorted: a set's order differs from run to run, and a seeded draw shouldn't.
    let allowed = rules.allowed.intersection(pool).sorted()
    guard !allowed.isEmpty, Double(count) * log2(Double(allowed.count)) >= minimumBits else { return nil }
    var characters: [Character] = []
    let kinds: [Set<Character>] = rules.required.isEmpty
      ? [Set("abcdefghijklmnopqrstuvwxyz"), Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ"), Set("0123456789")] : rules.required
    for kind in kinds {
      let choices = allowed.filter(kind.contains)
      if let character = choices.randomElement(using: &rng) { characters.append(character) } else if !rules.required.isEmpty { return nil }
    }
    if withSymbol, !characters.contains(where: symbols.contains) {
      guard let symbol = allowed.filter(symbols.contains).randomElement(using: &rng) else { return nil }
      characters.append(symbol)
    }
    guard characters.count <= count else { return nil }
    while characters.count < count { characters.append(allowed.randomElement(using: &rng)!) }
    return String(characters.shuffled(using: &rng))
  }
}

/// What a site's new-password box asks of a password: its `minlength`, `maxlength`, `passwordrules` and `pattern`. The
/// page writes them, so they only shape a password: rules nothing strong can meet get no suggestion.
public struct NewPasswordRules: Equatable, Sendable {
  public var minLength = 0
  public var maxLength: Int?
  /// The characters a password may have.
  public var allowed: Set<Character> = Self.printable
  /// At least one character of each.
  public var required: [Set<Character>] = []
  /// How many of the same character may stand in a row.
  public var maxConsecutive: Int?
  /// The box's `pattern` (a regular expression for the whole password). Only checks a password made without it.
  public var pattern: String?

  static let lower = Set("abcdefghijklmnopqrstuvwxyz")
  static let upper = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
  static let digit = Set("0123456789")
  static let special = Set("-~!@#$%^&*_+=`|(){}[]:;\"'<>,.?/\\")
  /// No space: easy to lose when a password is copied by hand.
  static let printable = lower.union(upper).union(digit).union(special)

  public init(minLength: Int? = nil, maxLength: Int? = nil, passwordRules: String? = nil, pattern: String? = nil) {
    self.minLength = max(minLength ?? 0, 0)
    self.maxLength = maxLength.flatMap { $0 > 0 ? $0 : nil }
    self.pattern = pattern.flatMap { $0.isEmpty ? nil : $0 }
    if let passwordRules { apply(passwordRules) }
  }

  func accepts(_ password: String) -> Bool {
    let characters = Array(password)
    guard characters.count >= max(minLength, SuggestedPassword.minimumLength), characters.count <= maxLength ?? .max,
          characters.allSatisfy(allowed.contains), required.allSatisfy({ characters.contains(where: $0.contains) }) else { return false }
    guard let maxConsecutive else { return true }
    var run = 0
    for (index, character) in characters.enumerated() {
      run = index > 0 && characters[index - 1] == character ? run + 1 : 1
      if run > maxConsecutive { return false }
    }
    return true
  }

  // MARK: The passwordrules attribute

  /// `minlength: 8; maxlength: 20; required: lower; required: upper, digit; allowed: [-_.]; max-consecutive: 2`. Several
  /// `required` each ask for one of theirs; what's required is allowed too. What can't be read is skipped.
  private mutating func apply(_ text: String) {
    var allowed: Set<Character>?
    for rule in Self.split(text, at: ";") {
      guard let colon = rule.firstIndex(of: ":") else { continue }
      let name = rule[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let value = rule[rule.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
      switch name {
      case "minlength":
        if let number = Int(value), number > 0 { minLength = max(minLength, number) }
      case "maxlength":
        if let number = Int(value), number > 0 { maxLength = min(maxLength ?? number, number) }
      case "max-consecutive":
        if let number = Int(value), number > 0 { maxConsecutive = min(maxConsecutive ?? number, number) }
      case "required":
        let characters = Self.characters(value)
        if !characters.isEmpty { required.append(characters) }
      case "allowed":
        let characters = Self.characters(value)
        if !characters.isEmpty { allowed = (allowed ?? []).union(characters) }
      default:
        break
      }
    }
    if allowed != nil || !required.isEmpty { self.allowed = required.reduce(allowed ?? []) { $0.union($1) } }
  }

  /// `upper, digit, [-_]`: every character any of them names.
  private static func characters(_ value: String) -> Set<Character> {
    var found: Set<Character> = []
    for part in split(value, at: ",") {
      let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
      switch name.lowercased() {
      case "lower": found.formUnion(lower)
      case "upper": found.formUnion(upper)
      case "digit": found.formUnion(digit)
      case "special": found.formUnion(special)
      case "ascii-printable", "unicode": found.formUnion(printable)
      default:
        if name.hasPrefix("["), name.hasSuffix("]"), name.count > 2 { found.formUnion(Set(name.dropFirst().dropLast()).intersection(printable)) }
      }
    }
    return found
  }

  /// Splits outside `[…]`, whose own characters can be `;`, `,` or `:`. A `]` in a set stands last, right before the
  /// one that closes it.
  private static func split(_ text: String, at separator: Character) -> [String] {
    var parts = [""], inSet = false
    let characters = Array(text)
    for (index, character) in characters.enumerated() {
      if character == separator, !inSet { parts.append(""); continue }
      if character == "[" { inSet = true }
      if character == "]", index + 1 >= characters.count || characters[index + 1] != "]" { inSet = false }
      parts[parts.count - 1].append(character)
    }
    return parts
  }
}

/// A page's `pattern` tried on a password. The page writes the expression, and one can be made to run for minutes: each
/// try stops after a moment, and counts as a no.
private struct PatternCheck {
  private let expression: NSRegularExpression
  private static let limit: TimeInterval = 0.02

  /// Nil for one that can't be read: the browser ignores it too.
  init?(_ pattern: String) {
    guard let expression = try? NSRegularExpression(pattern: "^(?:\(pattern))$") else { return nil }
    self.expression = expression
  }

  func accepts(_ password: String, until end: TimeInterval) -> Bool {
    let deadline = min(SuggestedPassword.workDone() + Self.limit, end)
    var matched = false
    expression.enumerateMatches(in: password, options: .reportProgress, range: NSRange(password.startIndex..., in: password)) { result, _, stop in
      if result != nil { matched = true }
      if matched || SuggestedPassword.workDone() > deadline { stop.pointee = true }
    }
    return matched
  }
}
