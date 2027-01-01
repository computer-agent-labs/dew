import Foundation

/// The keys a page seems to use itself, from what it says and what its key listeners' code names: a hint for the person
/// before they give one to a tweak, never proof. A site that keeps its keys elsewhere can't be told.
public struct PageKeys: Equatable, Sendable {
  public enum Sign: Equatable, Sendable {
    /// The page's own markup names the shortcut (`aria-keyshortcuts`, `accesskey`…).
    case said
    /// The code of a key listener on the window, document or body names the key; with which modifiers can't be told.
    case named
  }

  private let shortcuts: Set<Shortcut>
  let letters: Set<Character>
  /// What the letter shortcuts its markup names are held with (`[]`: nothing, they're single letters), for a shortcut like
  /// them. Nil: no pattern. Never from code: a ⌘K handler names a letter too.
  public let pattern: ShortcutModifiers?

  /// `said`: the values of `aria-keyshortcuts`, `data-hotkey` and `data-shortcut`. `access`: of `accesskey`, reached with
  /// ⌃⌥ on a Mac. `code`: the key listeners' source.
  public init(said: [String] = [], access: [String] = [], code: [String] = []) {
    let written = Set(said.flatMap(Self.shortcuts))
    pattern = Self.pattern(written)
    shortcuts = written.union(access.flatMap(Self.shortcuts).map { Shortcut($0.key, $0.modifiers.union([.control, .option])) })
    letters = code.reduce(into: []) { $0.formUnion(Self.named(in: $1)) }
  }

  /// The sign that the page uses `shortcut`, if there is one. A code's letter counts for any modifiers.
  public func sign(of shortcut: Shortcut) -> Sign? {
    if shortcuts.contains(Shortcut(shortcut.key, shortcut.modifiers)) { return .said }
    return letters.contains(shortcut.key.character) ? .named : nil
  }

  /// Two different letters or more with the same modifiers, and more of them than with any other; as many, and single
  /// letters go first. ⌘ shortcuts don't count: those are apps' and editors', and seldom left for a page. Nor does ⌃ beside the
  /// same one with ⌘, which is the other systems' form of it, or an `accesskey`, whose ⌃⌥ is the browser's choice.
  private static func pattern(_ written: Set<Shortcut>) -> ShortcutModifiers? {
    var found: [ShortcutModifiers: Set<Character>] = [:]
    for shortcut in written where ("a"..."z").contains(shortcut.key.character) && !shortcut.modifiers.contains(.command) {
      let twin = Shortcut(shortcut.key, shortcut.modifiers.subtracting(.control).union(.command))
      if shortcut.modifiers.contains(.control), written.contains(twin) { continue }
      found[shortcut.modifiers, default: []].insert(shortcut.key.character)
    }
    let most = found.values.map(\.count).max() ?? 0, kinds = found.filter { $0.value.count == most }.map(\.key)
    guard most > 1 else { return nil }
    return kinds.contains([]) ? [] : kinds.count == 1 ? kinds[0] : nil
  }

  /// A letter, a digit or a sign with its modifiers: "Shift+N Control+K", "s,/", "g c" (each key of a sequence), "Mod+K".
  private static func shortcuts(_ written: String) -> [Shortcut] {
    written.lowercased().split { $0.isWhitespace || $0 == "," }.compactMap { combination in
      var parts = combination.split(separator: "+").map(String.init)
      guard let key = parts.popLast(), key.count == 1 else { return nil }
      var held: ShortcutModifiers = []
      for part in parts {
        switch part {
        case "shift": held.insert(.shift)
        case "control", "ctrl": held.insert(.control)
        case "alt", "option": held.insert(.option)
        case "meta", "cmd", "command", "mod": held.insert(.command)
        default: return nil
        }
      }
      return Shortcut(ShortcutKey(key.first!), held)
    }
  }

  /// The letters and digits a listener's code compares with: `"n"`, `'N'`, `KeyN`, `Digit1`, or a key code.
  private static func named(in source: String) -> Set<Character> {
    let text = source as NSString
    return Set(forms.matches(in: source, range: NSRange(location: 0, length: text.length)).compactMap { match in
      func group(_ i: Int) -> String? { match.range(at: i).location == NSNotFound ? nil : text.substring(with: match.range(at: i)) }
      if let written = group(2) ?? group(3) ?? group(4) { return Character(written.lowercased()) }
      guard let code = group(5).flatMap(UInt8.init), (48...57).contains(code) || (65...90).contains(code) else { return nil }
      return Character(String(UnicodeScalar(code)).lowercased())
    })
  }
  private static let forms = try! NSRegularExpression(
    pattern: #"(["'`])([A-Za-z0-9])\1|\bKey([A-Z])\b|\bDigit([0-9])\b|(?:keyCode|which)\s*={2,3}\s*([0-9]{2})\b"#)
}
