import Foundation

/// Whether a page seems to use a key itself, from what it says and what its key listeners' code names: a hint for the
/// person before they give the key to a tweak, never proof.
public enum PageKeys {
  /// An `accesskey` ("n", reached with ⌃⌥ on a Mac) or an `aria-keyshortcuts` value ("Shift+N Control+K").
  public static func declares(_ written: String, key: String, modifiers: ShortcutModifiers) -> Bool {
    let key = key.lowercased()
    return written.lowercased().split(separator: " ").contains { combination in
      var parts = combination.split(separator: "+").map(String.init)
      guard parts.popLast() == key else { return false }
      var held: ShortcutModifiers = []
      for part in parts {
        switch part {
        case "shift": held.insert(.shift)
        case "control", "ctrl": held.insert(.control)
        case "alt", "option": held.insert(.option)
        case "meta", "cmd", "command": held.insert(.command)
        default: return false
        }
      }
      return held == modifiers || (parts.isEmpty && modifiers == [.control, .option])
    }
  }

  /// A listener's code that compares with the key: `"n"`, `'N'`, `KeyN` or its key code.
  public static func names(_ source: String, key: String) -> Bool {
    guard key.count == 1, let scalar = key.uppercased().unicodeScalars.first, scalar.isASCII, scalar.properties.isAlphabetic || ("0"..."9").contains(key) else { return false }
    let up = key.uppercased(), low = key.lowercased()
    var forms = ["\"\(low)\"", "'\(low)'", "`\(low)`", "\"\(up)\"", "'\(up)'", "`\(up)`"]
    forms.append(scalar.properties.isAlphabetic ? "Key\(up)" : "Digit\(up)")
    if forms.contains(where: source.contains) { return true }
    return source.range(of: "(keyCode|which)\\s*={2,3}\\s*\(scalar.value)\\b", options: .regularExpression) != nil
  }
}
