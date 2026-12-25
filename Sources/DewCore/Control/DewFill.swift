import Foundation

/// `dew fill`'s part that needs no page: its fields, how a value goes in, and what's said after.
///
/// A short value in a one-line field goes key by key, as a person types it, so a page that listens for keys (a date box that
/// parses as you type, a mask, a list that filters) sees each one; anything longer, or a text area or an editable box, goes
/// in one insertion with its last character as a key. Keys come from a US keyboard's table (`stroke(for:)`): the DOM `key`
/// and `code`, the Windows key code Chromium hands the page as `keyCode`, and the Mac key code. A character with no key
/// there (an emoji, CJK, an accented letter) and every control character (a new line, a tab) is inserted, never sent as a
/// key: a tab would move the focus, a new line would send a form.
public enum DewFill {
  public static let usage = "fill <field> <value> [<field> <value>…] [--tab <page>] [--in-place] [--settled] [--timeout s]"
  public static let summary = "Fills several fields of a page in one step, in order: pairs of a field (a ref from dew snapshot, a CSS selector, "
    + "text=… or x,y) and its new value, which replaces what it held. A drop-down list takes an option's text or value, a date or time field its value "
    + "(2026-11-29, 14:30). Says how each field reads after, and stops at the first that doesn't take its value. It never submits."

  public struct Field: Equatable, Sendable {
    public var target: String
    public var value: String
  }

  public struct Problem: Error, Equatable, CustomStringConvertible {
    public var description: String
  }

  /// The fields, from the command's words: a target and its value, in turn. A lone one means every value after it would go
  /// to the wrong field, so nothing is filled.
  public static func fields(_ words: [String]) throws -> [Field] {
    guard !words.isEmpty, words.count.isMultiple(of: 2) else {
      throw Problem(description: "give each field with its value: dew fill @3 \"Ann Lee\" @4 \"ann@example.com\""
                      + (words.isEmpty ? "" : " (\(words.count) words were given, so one has no pair)"))
    }
    var fields: [Field] = []
    for at in stride(from: 0, to: words.count, by: 2) {
      let target = words[at].trimmingCharacters(in: .whitespaces)
      guard !target.isEmpty else { throw Problem(description: "a field has no name: give a ref, a CSS selector, text=… or x,y before each value") }
      if DewArguments.coordinates(target) == .unusable { throw Problem(description: "\(target) isn't a usable point") }
      if target.hasPrefix("@"), (Int(target.dropFirst()) ?? 0) <= 0 { throw Problem(description: "\(target) isn't a ref: refs are @1, @2… from dew snapshot") }
      guard !fields.contains(where: { $0.target == target }) else { throw Problem(description: "\(target) is given twice") }
      fields.append(Field(target: target, value: words[at + 1]))
    }
    return fields
  }

  /// Longest value typed key by key.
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
  }

  public enum Step: Equatable, Sendable {
    /// One US key, down and up.
    case key(Character)
    /// `Input.insertText`.
    case insert(String)
  }

  /// How `text` goes to `editor`.
  public static func plan(_ text: String, editor: Editor) -> [Step] {
    guard let last = text.last else { return [] }
    if editor == .input || editor == .widget, text.count <= keyByKeyLimit {
      return text.map { stroke(for: $0) != nil ? .key($0) : .insert(String($0)) }
    }
    guard stroke(for: last) != nil else { return [.insert(text)] }
    let head = String(text.dropLast())
    return head.isEmpty ? [.key(last)] : [.insert(head), .key(last)]
  }

  /// How the field read after, from the page's own reading (`DewCommands.typingReadScript`): `accepted` (it holds the
  /// value), `unchanged` (it reads as before), `modified` (anything else: the page reformatted, trimmed or refused part of
  /// it), or `unverified` (Dew couldn't read it: a field the page draws itself).
  public enum ReadBack: String, Sendable {
    case accepted, unchanged, modified, unverified
  }

  /// One field's line. `value`: what it reads as, never a secret's.
  public static func line(field: String, _ status: ReadBack, why: String? = nil, value: String? = nil) -> String {
    let reads = value.map { ", it reads \(DewSnapshot.quote($0))" } ?? ""
    switch status {
    case .accepted: return "\(DewSnapshot.quote(field)): accepted"
    case .unchanged: return "\(DewSnapshot.quote(field)) didn't take its value\(reads)"
    case .modified: return "\(DewSnapshot.quote(field)): the page changed it\(reads)"
    case .unverified: return "\(DewSnapshot.quote(field)): not checked" + (why.map { " (\($0))" } ?? "")
    }
  }
}
