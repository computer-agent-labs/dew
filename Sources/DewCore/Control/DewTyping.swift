import Foundation

/// How `dew type` and `dew key` send text to a page. A short value in a one-line field goes key by key, as a person types
/// it, so a page that listens for keys (a date picker that parses as you type, a mask, a combo box that filters on
/// `keydown`) sees each one; anything longer, or a text area or an editable box, goes in one insertion with its last
/// character as a key. Keys come from a US keyboard's table (`stroke(for:)`): the DOM `key` and `code`, the Windows key
/// code Chromium hands the page as `keyCode`, and the Mac key code a Mac keyboard gives. A character with no key there
/// (an emoji, CJK, an accented letter) and every control character (a new line, a tab) is inserted, never sent as a key:
/// a tab would move the focus, a new line would send a form.
public enum DewTyping {
  /// Longest text typed key by key on its own (`--keys` types any length).
  public static let keyByKeyLimit = 64

  /// One key of a US keyboard, as `Input.dispatchKeyEvent` sends it.
  public struct Stroke: Equatable, Sendable {
    /// The DOM `key`: the character it types ("a", "A", "!").
    public var key: String
    /// The DOM `code`: the key's place on the keyboard ("KeyA", "Digit1", "Period").
    public var code: String
    /// What the page reads as `keyCode`: 190 for ".", 189 for "-" (never the character's ASCII value).
    public var windowsVirtualKeyCode: Int
    /// The Mac key code (`kVK_ANSI_*`) of that key.
    public var nativeVirtualKeyCode: Int
    /// Typed with Shift held.
    public var shift: Bool
    /// What the key types (the same as `key` for these).
    public var text: String { key }
  }

  /// The US keys, unshifted then shifted: character, DOM code, Windows key code, Mac key code.
  private typealias Key = (plain: Character, shifted: Character?, code: String, windows: Int, mac: Int)

  private static let keys: [Key] = {
    let letters: [(Character, Int)] = [("a", 0x00), ("s", 0x01), ("d", 0x02), ("f", 0x03), ("h", 0x04), ("g", 0x05), ("z", 0x06),
                                       ("x", 0x07), ("c", 0x08), ("v", 0x09), ("b", 0x0B), ("q", 0x0C), ("w", 0x0D), ("e", 0x0E),
                                       ("r", 0x0F), ("y", 0x10), ("t", 0x11), ("o", 0x1F), ("u", 0x20), ("i", 0x22), ("p", 0x23),
                                       ("l", 0x25), ("j", 0x26), ("k", 0x28), ("n", 0x2D), ("m", 0x2E)]
    var table: [Key] = letters.map { letter, mac -> Key in
      (plain: letter, shifted: Character(letter.uppercased()), code: "Key\(letter.uppercased())",
       windows: Int(letter.uppercased().unicodeScalars.first!.value), mac: mac)
    }
    let digits: [(Character, Character, Int)] = [("1", "!", 0x12), ("2", "@", 0x13), ("3", "#", 0x14), ("4", "$", 0x15), ("5", "%", 0x17),
                                                 ("6", "^", 0x16), ("7", "&", 0x1A), ("8", "*", 0x1C), ("9", "(", 0x19), ("0", ")", 0x1D)]
    table += digits.map { digit, shifted, mac -> Key in
      (plain: digit, shifted: shifted, code: "Digit\(digit)", windows: 48 + Int(String(digit))!, mac: mac)
    }
    table += [
      (plain: " ", shifted: nil, code: "Space", windows: 32, mac: 0x31),
      (plain: ";", shifted: ":", code: "Semicolon", windows: 186, mac: 0x29),
      (plain: "=", shifted: "+", code: "Equal", windows: 187, mac: 0x18),
      (plain: ",", shifted: "<", code: "Comma", windows: 188, mac: 0x2B),
      (plain: "-", shifted: "_", code: "Minus", windows: 189, mac: 0x1B),
      (plain: ".", shifted: ">", code: "Period", windows: 190, mac: 0x2F),
      (plain: "/", shifted: "?", code: "Slash", windows: 191, mac: 0x2C),
      (plain: "`", shifted: "~", code: "Backquote", windows: 192, mac: 0x32),
      (plain: "[", shifted: "{", code: "BracketLeft", windows: 219, mac: 0x21),
      (plain: "\\", shifted: "|", code: "Backslash", windows: 220, mac: 0x2A),
      (plain: "]", shifted: "}", code: "BracketRight", windows: 221, mac: 0x1E),
      (plain: "'", shifted: "\"", code: "Quote", windows: 222, mac: 0x27),
    ]
    return table
  }()

  private static let strokes: [Character: Stroke] = {
    var strokes: [Character: Stroke] = [:]
    for k in keys {
      strokes[k.plain] = Stroke(key: String(k.plain), code: k.code, windowsVirtualKeyCode: k.windows, nativeVirtualKeyCode: k.mac, shift: false)
      if let shifted = k.shifted {
        strokes[shifted] = Stroke(key: String(shifted), code: k.code, windowsVirtualKeyCode: k.windows, nativeVirtualKeyCode: k.mac, shift: true)
      }
    }
    return strokes
  }()

  /// The US key that types `character`, with Shift when it needs it; nil for anything else (control characters too).
  public static func stroke(for character: Character) -> Stroke? { strokes[character] }

  /// What Shift turns the key typing `character` into ("1" → "!", "a" → "A"); itself when Shift changes nothing.
  public static func shifted(_ character: Character) -> Character {
    keys.first { $0.plain == character }?.shifted ?? character
  }

  /// The field the text goes to, as the page script found it.
  public enum Editor: String, Sendable {
    /// A one-line `<input>` that takes text (text, search, email, tel, url, number, password).
    case input
    /// A `<textarea>`.
    case textarea
    /// An editable box (`contenteditable`).
    case editable
    /// A focused widget that isn't a native editor but takes keys as one (a `role=combobox` or `textbox` the page draws).
    case widget
    /// Another site's frame: Dew can't see what has focus inside it.
    case frame
  }

  /// `--keys`, `--paste`, or neither.
  public enum Mode: Sendable {
    case auto, keys, paste
  }

  public enum Step: Equatable, Sendable {
    /// One US key, down and up.
    case key(Character)
    /// `Input.insertText`.
    case insert(String)
  }

  /// How `text` goes to `editor`: key by key (a one-line field or a widget, up to `keyByKeyLimit` characters, or any
  /// length with `--keys`), each character with no US key inserted on its own; else inserted all but its last character,
  /// which goes as a key if it has one (so a page that waits for a key to react sees one), and in one insertion with
  /// `--paste`. Never a control character as a key. Into another site's frame, one insertion (`--keys` is refused there).
  public static func plan(_ text: String, editor: Editor, mode: Mode) -> [Step] {
    guard !text.isEmpty else { return [] }
    let characters = Array(text)
    switch mode {
    case .paste:
      return [.insert(text)]
    case .keys:
      return characters.map(keyOrInsert)
    case .auto:
      if (editor == .input || editor == .widget) && characters.count <= keyByKeyLimit { return characters.map(keyOrInsert) }
      // Another site's frame: Dew can't check where focus is inside it between events, so one insertion.
      if editor == .frame { return [.insert(text)] }
      guard let last = characters.last, stroke(for: last) != nil else { return [.insert(text)] }
      let head = String(characters.dropLast())
      return head.isEmpty ? [.key(last)] : [.insert(head), .key(last)]
    }
  }

  private static func keyOrInsert(_ character: Character) -> Step {
    stroke(for: character) != nil ? .key(character) : .insert(String(character))
  }

  /// How the field read after the text went in, from the page's own reading before and after (`DewCommands`'s typing
  /// script): `accepted` (it reads as the text put where the caret was), `unchanged` (it reads as before, though the
  /// text should have changed it), `modified` (anything else: the page reformatted, trimmed or refused part of it), or
  /// `unverified` (Dew couldn't read it: another site's frame, a widget the page draws).
  public enum ReadBack: String, Sendable {
    case accepted, unchanged, modified, unverified
  }

  /// The line `dew type` prints: how many characters, into what, how the field read after, and what it reads as when
  /// the text was its whole value and it isn't a secret (`value`).
  public static func summary(typed: Int, field: String?, readBack: ReadBack, why: String? = nil, value: String? = nil,
                             advanced: Int = 0, submitted: Bool = false) -> String {
    var line = "typed \(typed) character\(typed == 1 ? "" : "s")"
    if let field, !field.isEmpty { line += " into \(quoted(field))" }
    if advanced > 0 { line += " (the page moved on to the next box \(advanced == 1 ? "once" : "\(advanced) times"))" }
    switch readBack {
    case .accepted:
      line += ": accepted"
    case .unchanged:
      line += ", but the field didn't change: the page may refuse what was typed (dew snapshot shows it)"
    case .modified:
      line += value.map { ": the page changed it, it reads \(quoted($0))" } ?? ": modified by the page"
    case .unverified:
      line += ": unverified" + (why.map { " (\($0))" } ?? "")
    }
    if submitted { line += ", and pressed Return" }
    return line
  }

  /// The line for typing that stopped partway: what went, and why the rest didn't.
  public static func stopped(typed: Int, of total: Int, field: String?, why: String) -> String {
    var line = "typed \(typed) of \(total) characters"
    if let field, !field.isEmpty { line += " into \(quoted(field))" }
    return line + ", then stopped: \(why). The rest wasn't typed."
  }

  static func quoted(_ text: String) -> String {
    (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
      .map { String(decoding: $0, as: UTF8.self) } ?? "\"\(text)\""
  }
}
