import Foundation

/// A snapshot's text read back: each control as the page has it, whatever the rows' heads took out of the cells
/// (DewSnapshot+Rows.swift). What was read may be visited as it is, so an address said in two parts has to come out exactly.
public enum DewSnapshotText {
  public struct Control: Equatable, Sendable {
    public var ref: Int?
    public var name: String
    public var address: String?
    public init(ref: Int?, name: String, address: String? = nil) { self.ref = ref; self.name = name; self.address = address }
  }

  /// The addresses of the links in `text`, in order, as `DewSnapshot.Item.url` has them.
  public static func addresses(in text: String) -> [String] { controls(in: text).compactMap(\.address) }

  /// The controls in `text`, in order. A line that isn't a snapshot's gives none, or only its ` → address`.
  public static func controls(in text: String) -> [Control] {
    var found: [Control] = [], head: [Column]?
    for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      if let columns = Column.heads(line) { head = columns; continue }
      if let columns = head, let first = line.first, "@\"|".contains(first) {
        let cells = split(first == "|" ? " " + line : line, by: " | ")
        if columns.count == 1 { found += cells.flatMap { row([$0], columns) } } else { found += row(cells, columns) }
        continue
      }
      head = nil
      found += plain(line)
    }
    return found
  }

  // MARK: Plain lines

  /// `@3 link "Pricing" → /pricing @4 button "Go"`: the controls of a line that isn't a row's.
  private static func plain(_ line: String) -> [Control] {
    var found: [Control] = [], words = Words(line), current: Control?, listed = false
    func close() { if let control = current { found.append(control) }; current = nil }
    while let word = words.next() {
      if word.hasPrefix("@"), let ref = Int(word.dropFirst()) {
        close()
        listed = false
        current = Control(ref: ref, name: "")
        _ = words.next()
      } else if word == "→" {
        if current == nil { current = Control(ref: nil, name: "") }
        if current?.address == nil { current?.address = words.next() } else { _ = words.next() }
      } else if word == "=" {
        _ = words.next()
      } else if word == "options:" {
        // Quoted, with bars between: none is a name. What's after them on the line starts with its ref.
        listed = true
      } else if word.hasPrefix("\""), !listed, current != nil, current!.name.isEmpty, current!.address == nil {
        current!.name = unquoted(word)
      }
    }
    close()
    return found
  }

  /// The words of a line, a quoted one whole.
  private struct Words {
    private let characters: [Character]
    private var at = 0
    init(_ line: String) { characters = Array(line) }
    mutating func next() -> String? {
      while at < characters.count, characters[at] == " " { at += 1 }
      guard at < characters.count else { return nil }
      let start = at
      if characters[at] == "\"" {
        at = DewSnapshotText.quoteEnd(characters, at)
      } else {
        while at < characters.count, characters[at] != " " { at += 1 }
      }
      return String(characters[start..<at])
    }
  }

  /// Just past the quoted words that start at `start`.
  fileprivate static func quoteEnd(_ characters: [Character], _ start: Int) -> Int {
    var at = start + 1
    while at < characters.count, characters[at] != "\"" { at += characters[at] == "\\" ? 2 : 1 }
    return min(at + 1, characters.count)
  }

  /// `words` without the mark that some were cut (`DewSnapshot.more`). A page's own that end like it are quoted.
  static func unmarked(_ words: String) -> String {
    guard words.hasSuffix(DewSnapshot.moreEnd), let open = words.range(of: " (+", options: .backwards) else { return words }
    return String(words[..<open.lowerBound])
  }

  static func unquoted(_ words: String) -> String {
    guard words.count >= 2, words.hasPrefix("\""), words.hasSuffix("\"") else { return words }
    var out = String.UnicodeScalarView(), scalars = words.dropFirst().dropLast().unicodeScalars.makeIterator()
    while let scalar = scalars.next() {
      guard scalar == "\\", let next = scalars.next() else { out.append(scalar); continue }
      switch next {
      case "n": out.append("\n")
      case "t": out.append("\t")
      case "r": out.append("\r")
      case "u":
        let hex = String(String.UnicodeScalarView((0..<4).compactMap { _ in scalars.next() }))
        if let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) { out.append(scalar) }
      default: out.append(next)
      }
    }
    return String(out)
  }

  /// `text` cut at each `mark` that isn't in quotes. Quotes open only where a word starts.
  static func split(_ text: String, by mark: String, most: Int = .max) -> [String] {
    let characters = Array(text), mark = Array(mark)
    var parts: [String] = [], start = 0, at = 0
    while at < characters.count {
      if parts.count < most - 1, characters[at] == mark[0], at + mark.count <= characters.count, Array(characters[at..<(at + mark.count)]) == mark {
        parts.append(String(characters[start..<at]))
        at += mark.count
        start = at
        if at < characters.count, characters[at] == "\"" { at = quoteEnd(characters, at) }
      } else if characters[at] == "\"", at == 0 || characters[at - 1] == " " {
        at = quoteEnd(characters, at)
      } else {
        at += 1
      }
    }
    return parts + [String(characters[start...])]
  }

  // MARK: Rows

  private struct Column {
    enum Kind { case text, control, mixed }
    var kind: Kind
    var name: String?
    var address: String?

    /// The columns of a rows' head, `48 rows: link "{} lamp" → /p/{name-}-* | text | button "Add"`; nil for another line.
    static func heads(_ line: String) -> [Column]? {
      let line = line.drop { $0 == " " }
      guard line.first?.isNumber == true, let colon = line.range(of: ": "),
            line[..<colon.lowerBound].range(of: #"^\d+ (of \d+ )?rows( here of \d+)?( \(the others didn't fit\))?$"#, options: .regularExpression) != nil else { return nil }
      var columns = String(line[colon.upperBound...])
      for end in ["; nothing under ", "; each has "] { columns = DewSnapshotText.split(columns, by: end, most: 2)[0] }
      return DewSnapshotText.split(columns, by: " | ").map(Column.init)
    }

    init(_ said: String) {
      var words = Words(said), all: [String] = []
      while let word = words.next() { all.append(word) }
      let labeled = all.first?.hasPrefix("\"") == true
      let rest = labeled ? Array(all.dropFirst()) : all
      if all == ["…"] || rest == ["…"] { kind = .mixed; return }
      guard let role = rest.first, !role.hasPrefix("\""), role != "text", role.range(of: #"^h\d$"#, options: .regularExpression) == nil else {
        kind = .text
        name = rest.first { $0.hasPrefix("\"") }.map(DewSnapshotText.unquoted)
        return
      }
      kind = .control
      if rest.count > 1, rest[1].hasPrefix("\"") { name = DewSnapshotText.unquoted(rest[1]) }
      if let arrow = rest.firstIndex(of: "→"), arrow + 1 < rest.count {
        address = rest[arrow + 1] == "that" && arrow + 3 < rest.count ? "that of " + rest[arrow + 3] : rest[arrow + 1]
      }
    }
  }

  private struct Cell {
    var ref: Int?
    var words: String?
    var address: String?
  }

  /// What a control's cell says itself: `@12 Name = "value" → address (states)`.
  private static func cell(_ said: String) -> Cell {
    var cell = Cell(), rest = said
    if rest.hasPrefix("@") {
      let number = rest.dropFirst().prefix { $0.isNumber }
      cell.ref = Int(number)
      rest = String(rest.dropFirst(number.count + 1))
    } else {
      rest = String(rest.drop { $0 != " " })
    }
    rest = split(rest, by: " options: ", most: 2)[0]
    let parts = split(rest, by: " → ", most: 2)
    if parts.count == 2 { cell.address = String(parts[1].prefix { $0 != " " }) }
    var words = split(parts[0], by: " = \"", most: 2)[0]
    if words.hasSuffix(")"), !words.dropFirst().hasPrefix("\"") || !words.hasSuffix("\""), let open = words.range(of: " (", options: .backwards) {
      let states = words[open.upperBound...]
      if states.first?.isLetter == true { words = String(words[..<open.lowerBound]) }
    }
    words = unmarked(words)
    if words.first == " " { words.removeFirst() }
    if !words.isEmpty { cell.words = unquoted(words) }
    return cell
  }

  private static func row(_ said: [String], _ columns: [Column]) -> [Control] {
    let cells = columns.indices.map { $0 < said.count && !said[$0].isEmpty ? said[$0] : nil }
    let own = columns.indices.map { i in cells[i].flatMap { columns[i].kind == .control ? cell($0) : nil } }
    /// The words of a column's cell, those the head has among them.
    func words(_ i: Int, _ depth: Int = 0) -> String {
      guard columns.indices.contains(i), cells[i] != nil, depth < 3 else { return "" }
      let template = columns[i].name
      guard columns[i].kind == .control else {
        let said = unquoted(unmarked(cells[i]!))
        return template.map { $0.replacingFirst("{}", with: said) } ?? said
      }
      let said = own[i]?.words
      guard let template else { return said ?? "" }
      if template.contains("{}") { return template.replacingFirst("{}", with: said ?? "") }
      if let said { return said }
      guard let (sign, other) = number(in: template) else { return template }
      return template.replacingFirst(sign, with: words(other, depth + 1))
    }
    func address(_ i: Int, _ depth: Int = 0) -> String? {
      guard columns.indices.contains(i), let cell = own[i], depth < 2 else { return nil }
      guard let template = columns[i].address else { return cell.address }
      if template.hasPrefix("that of ") { return Int(template.dropFirst(8)).flatMap { address($0 - 1, depth + 1) } }
      if !template.contains("*"), let own = cell.address { return own }
      var out = template
      // The page's own part last: what's in it isn't a sign.
      if let (sign, other) = number(in: out) { return out.replacingFirst(sign, with: words(other)) }
      let parts = out.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: false).map { DewSnapshot.Column.filled(String($0), words(i)) }
      out = parts.joined(separator: cell.address ?? "")
      return out
    }
    return columns.indices.flatMap { i -> [Control] in
      guard let said = cells[i] else { return [] }
      switch columns[i].kind {
      case .text: return []
      case .mixed: return plain(said)
      case .control: return [Control(ref: own[i]?.ref, name: words(i), address: address(i))]
      }
    }
  }

  /// `{2}` in a template, and the column it names, from 0.
  private static func number(in template: String) -> (sign: String, column: Int)? {
    guard let range = template.range(of: #"\{\d+\}"#, options: .regularExpression), let number = Int(template[range].dropFirst().dropLast()) else { return nil }
    return (String(template[range]), number - 1)
  }
}
