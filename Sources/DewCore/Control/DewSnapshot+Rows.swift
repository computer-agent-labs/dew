import Foundation

/// A snapshot's short text. The items are the same ones, in the same order, each control with its ref: what's said
/// over and over is said once.
///
/// - Rows of one shape (a table's rows, a shop's cards, a mailbox) are lines of cells under one head, by the row and
///   column the page itself puts each item in (`Place`), so an empty cell shows as one. Only where every value is known
///   to belong to its column: what can't be told apart in every row stays together in one cell, and a table's row that
///   doesn't fit its grid is lines (`rowPlaces`). A value under another's heading is worse than a longer read.
/// - What every row's cell shares is in the head: a button's name, the start of the addresses, words said in another
///   cell already (`Column`). Everything taken out can be put back exactly (`DewSnapshotText`).
/// - Words and links on one line of the page are on one line.
/// - A menu's or footer's many links are one line saying how many, the first ones, their refs and what reads them all
///   (`folds`). Its fields and buttons stay.
///
/// Where rows would come out longer than a line for each item, they're said that way.
extension DewSnapshot {
  /// Where an item sits among rows of one shape.
  public struct Place: Equatable, Sendable {
    public var group: Int
    /// Counted from 0; a table's row of headings is -1.
    public var row: Int
    public var column: Int
    public init(group: Int, row: Int, column: Int) { self.group = group; self.row = row; self.column = column }
  }

  /// Rows of one shape: how many the page says there are in all (0: it doesn't), which of a table's cells each column's
  /// items are in (none: a column is a cell of its own), the heading over each cell, and the first row whose words aren't
  /// all listed (`textsLost`).
  public struct RowGroup: Equatable, Sendable {
    public var total: Int
    public var headings: [Int: String]
    public var cells: [Int: Int]
    public var lostFrom: Int?
    public init(total: Int = 0, headings: [Int: String] = [:], cells: [Int: Int] = [:], lostFrom: Int? = nil) {
      self.total = total; self.headings = headings; self.cells = cells; self.lostFrom = lostFrom
    }
  }

  /// What a snapshot's text may leave to another read: a menu's many links, or nothing.
  public enum Folding: Equatable, Sendable { case menus, nothing }

  public static let rowsLeast = 3
  static let foldedLinksLeast = 13
  static let columnsMost = 24

  /// What stands in a head for the part a row says, or that another of its cells says.
  enum Sign: Int, Comparable {
    case words, address, column, addressOf, dashes, underscores, name
    static func < (a: Sign, b: Sign) -> Bool { a.rawValue < b.rawValue }
    var meaning: String {
      switch self {
      case .words: "{} is the cell's words"
      case .address: "* its part of the address"
      case .column: "{2} the words of cell 2"
      case .addressOf: "\"that of 2\" cell 2's address"
      case .dashes: "{name-} the name in small letters with dashes"
      case .underscores: "{name_} the name with underscores"
      case .name: "{name} the name"
      }
    }
  }

  /// What the signs in the heads mean, in a line; nil without any.
  static func legend(_ signs: Set<Sign>) -> String? {
    signs.isEmpty ? nil : "in a rows line, " + signs.sorted().map(\.meaning).joined(separator: ", ")
  }

  // MARK: Lines

  /// A piece of the text: one line, or a head and its rows. What's cut when it's too long goes by `Line`.
  struct Line {
    var text: String
    var items: [Item]
    /// The rows this one is of (`Block.rows`' index), for a head that says how many of them are here.
    var rows: Int?
    var isHead = false
    /// How many rows it says.
    var count = 0
    var depth = 0
    /// Off screen first, then text, headings, controls (`dropOrder`), each from the end.
    var rank: (Int, Int) {
      (items.contains(where: \.onScreen) ? 1 : 0, items.map { DewSnapshot.dropOrder($0.kind) }.max() ?? 3)
    }
  }

  /// `items` as lines.
  func lines(_ items: [Item], folding: Folding) -> (lines: [Line], legend: String?) {
    var maker = LineMaker(groups: groups, folding: folding, rowsMade: 0)
    // Nothing is folded away from a page that has little else.
    if folding == .menus, LineMaker.leftOver(items) < 5 { maker.folding = .nothing }
    let lines = maker.lines(items[...], without: [])
    return (lines, Self.legend(maker.signs))
  }

  struct LineMaker {
    var groups: [RowGroup]
    var folding: Folding
    var rowsMade: Int
    /// What stands for something in the heads made so far.
    var signs: Set<Sign> = []

    /// The part of `items` that `items[at]`, a landmark, holds.
    static func holds(_ items: ArraySlice<Item>, _ at: Int) -> Range<Int> {
      var end = at + 1
      while end < items.endIndex, items[end].depth > items[at].depth { end += 1 }
      return at + 1..<end
    }

    static func isMenu(_ item: Item) -> Bool {
      item.kind == .landmark && (item.role == "navigation" || item.role == "contentinfo")
    }

    /// A menu with many links, whose names are words (page numbers aren't folded).
    static func folds(_ items: ArraySlice<Item>, _ at: Int) -> Bool {
      guard isMenu(items[at]) else { return false }
      let links = leaves(items, holds(items, at)).filter { items[$0].kind == .control }.map { items[$0] }
      return links.count >= DewSnapshot.foldedLinksLeast && links.reduce(0) { $0 + $1.name.count } > links.count * 4
    }

    /// What a folded menu leaves to another read: its plain links, words, headings and the parts' names. Not its fields and
    /// buttons, a link that's open, picked or off, what the page says to the person now, nor a dialog or a frame with all
    /// that's in it.
    static func leaves(_ items: ArraySlice<Item>, _ inside: Range<Int>) -> [Int] {
      var out: [Int] = [], at = inside.lowerBound
      while at < inside.upperBound {
        let item = items[at]
        if item.kind == .frame || item.kind == .landmark && ["dialog", "alertdialog"].contains(item.role) { at = max(at + 1, holds(items, at).upperBound); continue }
        if !item.notice, !item.held, item.kind != .control || item.role == "link" && item.ref != nil && item.states.isEmpty { out.append(at) }
        at += 1
      }
      return out
    }

    /// Items outside every menu that would be folded.
    static func leftOver(_ items: [Item]) -> Int {
      var count = 0, at = 0
      while at < items.count {
        if folds(items[...], at) { at = holds(items[...], at).upperBound } else {
          if items[at].kind != .landmark { count += 1 }
          at += 1
        }
      }
      return count
    }

    mutating func lines(_ items: ArraySlice<Item>, without said: Set<Int>) -> [Line] {
      var out: [Line] = [], at = items.startIndex
      // The item the last line ends with, while it's a plain line.
      var ended: Int?
      while at < items.endIndex {
        if folding == .menus, DewSnapshot.LineMaker.folds(items, at) {
          let inside = Self.holds(items, at)
          out += folded(items, at, inside)
          at = inside.upperBound
          continue
        }
        if let place = items[at].places.first(where: { !said.contains($0.group) }) {
          var end = at + 1
          while end < items.endIndex, items[end].places.contains(where: { $0.group == place.group }) { end += 1 }
          let part = items[at..<end]
          let before = signs
          let plain = lines(part, without: said.union([place.group])), plainSigns = signs
          signs = before
          // Signs cost their place in the line that says what they mean too.
          func cost(_ signs: Set<Sign>) -> Int { DewSnapshot.legend(signs)?.count ?? 0 }
          if let rows = rows(part, group: place.group), Self.length(rows) + cost(signs) < Self.length(plain) + cost(plainSigns) {
            out += rows
          } else {
            out += plain
            signs = plainSigns
          }
          at = end
          continue
        }
        let text = DewSnapshot.line(items[at])
        // On one line of the page, or a few words after a few words: on one line here.
        // Not across rows: their words would run together.
        let short = items[at].kind == .text && items[at].name.count <= 40 && !items[at].notice && !items[at].startsRow
          && out.last?.items.last.map { $0.places.map(\.row) == items[at].places.map(\.row) } ?? true
        if items[at].glued || short && (out.last?.items.allSatisfy { $0.kind == .text && $0.name.count <= 40 && !$0.notice } ?? false), ended == at - 1, let before = out.last?.items.last, before.depth == items[at].depth, before.options == nil,
           [.control, .text].contains(before.kind), [.control, .text].contains(items[at].kind), out[out.count - 1].text.count + text.count < (items[at].glued ? 400 : 160) {
          out[out.count - 1].text += " " + text
          out[out.count - 1].items.append(items[at])
        } else {
          out.append(Line(text: Self.indent(items[at].depth) + text, items: [items[at]], depth: items[at].depth))
        }
        ended = at
        at += 1
      }
      return out
    }

    static func indent(_ depth: Int) -> String { String(repeating: "  ", count: depth) }

    static func length(_ lines: [Line]) -> Int { lines.reduce(0) { $0 + $1.text.count + 1 } }

    /// A menu's line, saying what it left out, and under it what stays (`leaves`).
    mutating func folded(_ items: ArraySlice<Item>, _ at: Int, _ inside: Range<Int>) -> [Line] {
      let left = Self.leaves(items, inside), gone = Set(left)
      let links = left.map { items[$0] }.filter { $0.kind == .control }
      let refs = links.compactMap(\.ref)
      let size = left.reduce(0) { $0 + DewSnapshot.line(items[$1]).count + 1 }
      let texts = left.count { items[$0].kind != .control && !items[$0].name.isEmpty }
      let titles = left.map { items[$0] }.filter { $0.kind == .heading }.map(\.name)
      let names = (titles.count > 2 ? titles : links.map(\.name)).filter { !$0.isEmpty }.prefix(6)
      let text = Self.indent(items[at].depth) + DewSnapshot.line(items[at])
        + ": \(links.count) links\(texts == 0 ? "" : " and \(texts) \(texts == 1 ? "text" : "texts")") folded, \(DewSnapshot.refRuns(refs)), \(size) characters (" + names.map(DewSnapshot.quote).joined(separator: ", ")
        + " …): dew snapshot --part @\(refs[0])"
      var lines = [Line(text: text, items: [items[at]] + left.map { items[$0] }, depth: items[at].depth)]
      for index in inside where !gone.contains(index) {
        lines.append(Line(text: Self.indent(items[index].depth) + DewSnapshot.line(items[index]), items: [items[index]], depth: items[index].depth))
      }
      return lines
    }

    // MARK: Rows

    /// `items`, all in `group`, as a head and a line for each row; nil when they aren't rows a table can say.
    mutating func rows(_ items: ArraySlice<Item>, group: Int) -> [Line]? {
      guard !items.contains(where: { $0.kind == .landmark || $0.kind == .frame }) else { return nil }
      let said = groups.indices.contains(group) ? groups[group] : RowGroup()
      var rows: [(row: Int, items: [(column: Int, item: Item)])] = [], heading: [Item] = [], titles: [Item] = []
      for item in items {
        guard let place = item.places.first(where: { $0.group == group }) else { return nil }
        if place.row < 0 { if item.kind == .control || place.row < -1 { heading.append(item) } else { titles.append(item) }; continue }
        if rows.last?.row != place.row { rows.append((place.row, [])) }
        rows[rows.count - 1].items.append((place.column, item))
      }
      guard rows.count >= DewSnapshot.rowsLeast, !rows.contains(where: { Self.isProse($0.items.map(\.item)) }) else { return nil }

      // What's in one place of a row (a cell's name and note, five boxes to tick) is a column each only when every row
      // that has any of it has the same: with one missing, which one can't be told, and the row would slide left. Else
      // it's one cell, as is a cell with one thing in each row, whatever it is there.
      struct Key: Hashable { var column: Int, nth: Int }
      let counts = rows.map { row in row.items.reduce(into: [Int: Int]()) { $0[$1.column, default: 0] += 1 } }
      func cellOf(_ column: Int) -> Int { said.cells.isEmpty ? column : said.cells[column] ?? -1 - column }
      var apart: Set<Int> = [], home: [Int: Int] = [:]
      for (_, columns) in Dictionary(grouping: Set(counts.flatMap(\.keys)), by: { said.cells[$0] ?? -1 - $0 }) {
        let here = counts.map { row in row.filter { columns.contains($0.key) } }.filter { !$0.isEmpty }
        let one = columns.count > 1 && here.allSatisfy { $0.values.reduce(0, +) == 1 }
        if !one, here.allSatisfy({ $0 == here[0] }), here[0].values.max()! <= 12 { apart.formUnion(columns) } else { for column in columns { home[column] = columns.min()! } }
      }
      var order: [Key] = []
      let keyed = rows.map { row in
        var seen: [Int: Int] = [:]
        return row.items.map { entry -> (key: Key, item: Item) in
          let nth = apart.contains(entry.column) ? seen[entry.column, default: 0] : 0
          seen[entry.column, default: 0] += 1
          return (Key(column: home[entry.column] ?? entry.column, nth: nth), entry.item)
        }
      }
      // Columns in the order a row has them: a new one goes after the one before it there.
      for row in keyed {
        var before: Key?
        for (key, _) in row {
          if !order.contains(key) { order.insert(key, at: before.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0) }
          before = key
        }
      }
      // A table's cells are in its own order, blank ones or not.
      if !said.cells.isEmpty { order = order.enumerated().sorted { (cellOf($0.element.column), $0.offset) < (cellOf($1.element.column), $1.offset) }.map(\.element) }
      let place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
      // Read across, a row says its words in the page's order; else it isn't one for a table (prose with links in it).
      for row in keyed where zip(row, row.dropFirst()).contains(where: { place[$0.key]! > place[$1.key]! }) { return nil }
      guard order.count <= DewSnapshot.columnsMost || !said.headings.isEmpty else { return nil }
      var columns = order.map { key in
        Column(cells: keyed.map { row in row.filter { $0.key == key }.map(\.item) }, label: key.nth == 0 ? said.headings[cellOf(key.column)] : nil)
      }
      Column.settle(&columns)
      for column in columns where column.everywhere == nil { signs.formUnion(column.signs) }
      let shown = columns.filter { $0.everywhere == nil }, everywhere = columns.filter { $0.everywhere != nil }
      guard !shown.isEmpty else { return nil }
      // Mostly empty cells: rows alike only in their boxes (a form's fields, each of its own kind). A table's headings say what
      // an empty one means.
      let filled = shown.reduce(0) { $0 + $1.cells.filter { !$0.isEmpty }.count }
      guard filled * 2 >= shown.count * rows.count || !said.headings.isEmpty else { return nil }
      // `{2}` in a head is the words of the head's second column.
      let numbers = Dictionary(uniqueKeysWithValues: columns.indices.filter { columns[$0].everywhere == nil }.enumerated().map { ($1, $0 + 1) })
      let blank = said.headings.filter { heading in !order.contains { cellOf($0.column) == heading.key } }.sorted { $0.key < $1.key }.map(\.value)
      var head = shown.map { $0.head(numbers) }.joined(separator: " | ")
      if !everywhere.isEmpty {
        let same = everywhere.map { column in (column.label.map { DewSnapshot.quote($0) + " " } ?? "") + (column.everywhere ?? "") }
        head += "; each has " + same.joined(separator: ", ")
      }
      if let from = said.lostFrom, let first = rows.firstIndex(where: { $0.row >= from }) {
        head += "; words from row \(first + 1) on aren't listed"
      } else if !blank.isEmpty { head += "; nothing under " + blank.map(DewSnapshot.quote).joined(separator: ", ") }
      let depth = items.first?.depth ?? 0, indent = Self.indent(depth), of = said.total > rows.count + 1 ? " here of \(said.total)" : ""
      rowsMade += 1
      var lines: [Line] = []
      if !heading.isEmpty { lines.append(Line(text: indent + heading.map(DewSnapshot.line).joined(separator: " "), items: heading, depth: depth)) }
      lines.append(Line(text: indent + "\(rows.count) rows\(of): " + head, items: titles, rows: rowsMade, isHead: true, depth: depth))
      /// A line starts with a ref, a quote or a bar, so no words of the page's can pass for a line of Dew's.
      func safe(_ cell: String, _ index: Int) -> String {
        cell.isEmpty || cell.hasPrefix("@") || cell.hasPrefix("\"") || !shown[0].isText ? cell : DewSnapshot.quote(cell)
      }
      if shown.count == 1 {
        // One thing a row: several on a line.
        var line = Line(text: "", items: [], rows: rowsMade, depth: depth)
        for index in rows.indices {
          let cell = shown[0].cell(index, columns), more = line.count == 0 ? safe(cell, index) : " | " + cell
          line.text += more
          line.items += rows[index].items.map(\.item)
          line.count += 1
          if line.count == 20 || line.text.count > 300 || index == rows.count - 1 {
            lines.append(line)
            line = Line(text: "", items: [], rows: rowsMade, depth: depth)
          }
        }
        return lines
      }
      for index in rows.indices {
        var cells = shown.map { $0.cell(index, columns) }
        while cells.count > 1, cells.last == "" { cells.removeLast() }
        cells[0] = safe(cells[0], index)
        let text = cells.joined(separator: " | ")
        lines.append(Line(text: text.hasPrefix(" ") ? String(text.dropFirst()) : text, items: rows[index].items.map(\.item), rows: rowsMade, count: 1, depth: depth))
      }
      return lines
    }

    /// A sentence with a link in it: cells would tear it apart.
    static func isProse(_ items: [Item]) -> Bool {
      var words = 0, link = false
      for item in items {
        if !item.glued { (words, link) = (0, false) }
        if item.kind != .text { link = words > 0; continue }
        words += item.name.count
        if link, words >= 40 { return true }
      }
      return false
    }

    init(groups: [RowGroup], folding: Folding, rowsMade: Int) { self.groups = groups; self.folding = folding; self.rowsMade = rowsMade }
  }

  // MARK: Fitting

  /// The lines that fit in `maxChars`, and how many were left out: off screen first, then text, headings, controls, each
  /// from the end. A row goes whole, and its head says how many are left. A landmark or a head with nothing left under it
  /// goes too.
  static func fit(_ lines: [Line], maxChars: Int) -> (kept: [Line], dropped: Int) {
    var lines = lines, keep = [Bool](repeating: true, count: lines.count)
    var total = lines.reduce(0) { $0 + $1.text.count + 1 }
    guard total > maxChars else { return (lines, 0) }
    let order = lines.indices.filter { !lines[$0].isHead && lines[$0].rank.1 < 3 }.map { (index: $0, rank: lines[$0].rank) }
      .sorted { ($0.rank.0, $0.rank.1, -$0.index) < ($1.rank.0, $1.rank.1, -$1.index) }
    for (index, _) in order where total > maxChars {
      keep[index] = false
      total -= lines[index].text.count + 1
    }
    let rows = lines.indices.filter { lines[$0].rows != nil && !lines[$0].isHead }
    for index in lines.indices.reversed() where keep[index] {
      if lines[index].isHead {
        let rowLines = rows.filter { lines[$0].rows == lines[index].rows }
        let all = rowLines.reduce(0) { $0 + lines[$1].count }, left = rowLines.reduce(0) { $0 + (keep[$1] ? lines[$1].count : 0) }
        keep[index] = left > 0
        if left < all {
          lines[index].text = lines[index].text.replacingFirst("\(all) rows", with: "\(left) of \(all) rows").replacingFirst(": ", with: " (the others didn't fit): ")
        }
      } else if lines[index].items.first?.kind == .landmark, lines[index].items.count == 1 {
        let under = lines[(index + 1)...].prefix { $0.depth > lines[index].depth }
        if !under.isEmpty, !under.indices.contains(where: { keep[$0] }) { keep[index] = false }
      }
    }
    return (lines.indices.filter { keep[$0] }.map { lines[$0] }, keep.filter { !$0 }.count)
  }

  // MARK: Columns

  /// One column of rows: what all its cells share goes in the head, and a cell says the rest.
  struct Column {
    var cells: [[Item]]
    var label: String?
    /// One item at most in each cell, all of one kind and role.
    var item: Item?
    var isText: Bool { item.map { $0.kind != .control } ?? false }
    /// The same words in every row: said in the head alone.
    var everywhere: String?
    /// A control's name in the head: `{}` is the cell's words, `{2}` the second column's.
    var name: (before: String, middle: Middle, after: String)?
    var url: (before: String, middle: Middle, after: String)?
    var sameValue = false, sameStates = false, sameOptions = false

    var signs: Set<Sign> {
      var signs: Set<Sign> = []
      for (part, own) in [(name, Sign.words), (url, .address)] {
        guard let part else { continue }
        switch part.middle {
        case .cell: signs.insert(own)
        case .column: signs.insert(.column)
        case .addressOf: signs.insert(.addressOf)
        case .none: break
        }
        guard own == .address else { continue }
        for (form, sign) in [(Form.asIs, Sign.name), (.dashes, .dashes), (.underscores, .underscores)] where (part.before + part.after).contains("{\(form.rawValue)}") { signs.insert(sign) }
      }
      return signs
    }

    enum Middle: Equatable {
      /// The cell says it.
      case cell
      /// Nothing varies.
      case none
      /// Another column's words.
      case column(Int)
      /// Where another column's link goes.
      case addressOf(Int)
    }
    /// How an address spells a name.
    enum Form: String, CaseIterable, Sendable {
      case asIs = "name", dashes = "name-", underscores = "name_"
      func of(_ name: String) -> String {
        switch self {
        case .asIs: name
        case .dashes: name.lowercased().replacingOccurrences(of: " ", with: "-")
        case .underscores: name.replacingOccurrences(of: " ", with: "_")
        }
      }
    }

    init(cells: [[Item]], label: String?) {
      self.cells = cells
      self.label = label
      let all = cells.flatMap { $0 }
      if let first = all.first, cells.allSatisfy({ $0.count <= 1 }), all.allSatisfy({ $0.kind == first.kind && $0.role == first.role && $0.level == first.level }) { item = first }
    }

    /// What the cells of each column share, found for all of them: a column that says another's words points at it, never
    /// at one that points itself.
    static func settle(_ columns: inout [Column]) {
      let words = columns.map { column in column.item == nil ? nil : column.cells.map { $0.first?.name } }
      var points: Set<Int> = [], pointedAt: Set<Int> = []
      /// The column whose words are `middles` in most rows (a row where they aren't says its own).
      func column(saying middles: [String?], for own: Int) -> Int? {
        guard !pointedAt.contains(own) else { return nil }
        let here = middles.filter { $0 != nil }.count
        return columns.indices.first { other in
          guard other != own, !points.contains(other), columns[other].everywhere == nil, let said = words[other] else { return false }
          return mostly(zip(middles, said).filter { $0 != nil && $0 == $1 }.count, of: here)
        }
      }
      for i in columns.indices where columns[i].isText {
        let cells = columns[i].cells.map(\.first), item = columns[i].item!
        // Words that run on from what's before them stay where they are.
        if cells.allSatisfy({ $0?.name == item.name && $0?.glued == false && $0?.clipped == 0 }) {
          columns[i].everywhere = (item.kind == .heading ? "h\(item.level ?? 2) " : "") + DewSnapshot.quote(item.name)
        } else if let found = shared(cells.map { $0?.name }, breaks: { $0 == " " }), found.middle == .cell, found.before.count + found.after.count >= 8 {
          columns[i].name = found
        }
      }
      let controls = columns.indices.filter { columns[$0].item != nil && !columns[$0].isText && columns[$0].cells.filter { !$0.isEmpty }.count > 1 }
      for i in controls {
        let item = columns[i].item!, here = columns[i].cells.compactMap(\.first)
        columns[i].sameValue = here.allSatisfy { $0.value == item.value && $0.valueClipped == 0 }
        columns[i].sameStates = here.allSatisfy { $0.states == item.states }
        columns[i].sameOptions = here.allSatisfy { $0.options == item.options && $0.moreOptions == item.moreOptions }
      }
      // Names with words round another column's ("Select SH-104") first, then those that are another's.
      for pass in 0..<2 {
        for i in controls where columns[i].name == nil {
          let names = columns[i].cells.map { $0.first?.name }
          if pass == 0 {
            guard let found = shared(names, breaks: { $0 == " " }) else { continue }
            guard found.middle == .cell else { columns[i].name = found; continue }
            if let other = column(saying: middles(names, found), for: i) {
              columns[i].name = (found.before, .column(other), found.after)
              points.insert(i); pointedAt.insert(other)
            } else if column(saying: names, for: i) == nil { columns[i].name = found }
          } else if let other = column(saying: names, for: i) {
            columns[i].name = ("", .column(other), "")
            points.insert(i); pointedAt.insert(other)
          }
        }
      }
      for i in controls {
        let urls = columns[i].cells.map { $0.first?.url }
        guard columns[i].cells.allSatisfy({ $0.isEmpty || ($0[0].url ?? "").isEmpty == false }) else { continue }
        if let twin = controls.first(where: { other in other < i && zip(urls, columns[other].cells).allSatisfy { $0 == nil || $0 == $1.first?.url } }) {
          columns[i].url = ("", .addressOf(twin), "")
          continue
        }
        let breaks: (Character) -> Bool = { "/=-_&?#.:".contains($0) }
        columns[i].url = shared(urls, breaks: breaks)
        guard columns[i].url?.middle != Middle.none else { continue }
        if let found = columns[i].url, let said = columns.indices.first(where: { other in
          words[other].map { zip(middles(urls, found), $0).allSatisfy { $0 == nil || $0 == $1 } } ?? false && !(other == i)
        }) {
          columns[i].url!.middle = .column(said)
          continue
        }
        for form in Form.allCases {
          // The name put aside, what's left of the addresses is the same, or varies in one place.
          let names = columns[i].cells.map { $0.first.map { form.of($0.name) } }
          guard zip(urls, names).allSatisfy({ url, name in url == nil || name!.count >= 3 && url!.contains(name!) }) else { continue }
          let rest = zip(urls, names).map { url, name in url.map { $0.replacingFirst(name!, with: "\u{1}") } }
          guard let found = shared(rest, breaks: { breaks($0) || $0 == "\u{1}" }), found.before.contains("\u{1}") || found.after.contains("\u{1}") else { continue }
          let mark = "{\(form.rawValue)}"
          columns[i].url = (found.before.replacingOccurrences(of: "\u{1}", with: mark), found.middle, found.after.replacingOccurrences(of: "\u{1}", with: mark))
          break
        }
      }
    }

    static func mostly(_ count: Int, of all: Int) -> Bool { count >= 3 && count * 5 >= all * 4 || count > 1 && count == all }

    static func middles(_ all: [String?], _ found: (before: String, middle: Middle, after: String)) -> [String?] {
      all.map { $0.map { String($0.dropFirst(found.before.count).dropLast(found.after.count)) } }
    }

    /// What `all` start and end with, cut where a word ends, and what's between; nil when they share too little to say.
    static func shared(_ all: [String?], breaks: (Character) -> Bool) -> (before: String, middle: Middle, after: String)? {
      let here = all.compactMap { $0 }
      guard let first = here.first, here.count > 1 else { return nil }
      let plain: (String) -> Bool = { text in !text.contains { "{}*".contains($0) } }
      let most = Dictionary(here.map { ($0, 1) }, uniquingKeysWith: +).max { ($0.value, $1.key) < ($1.value, $0.key) }!
      if mostly(most.value, of: here.count) { return plain(most.key) ? (most.key, .none, "") : nil }
      var before = first
      for text in here.dropFirst() { before = String(before.commonPrefix(with: text, options: .literal)) }
      before = String(before[..<(before.lastIndex(where: breaks).map(before.index(after:)) ?? before.startIndex)])
      var after = String(first.dropFirst(before.count).reversed())
      for text in here.dropFirst() { after = String(after.commonPrefix(with: String(text.dropFirst(before.count).reversed()), options: .literal)) }
      after = String(after[..<(after.lastIndex(where: breaks).map(after.index(after:)) ?? after.startIndex)].reversed())
      return before.count + after.count >= 3 && plain(before + after) ? (before, .cell, after) : nil
    }

    static func said(_ template: (before: String, middle: Middle, after: String), _ numbers: [Int: Int], own: String) -> String {
      let middle = switch template.middle {
      case .cell: own
      case .none: ""
      case .column(let other): "{\(numbers[other] ?? 0)}"
      case .addressOf(let other): "that of \(numbers[other] ?? 0)"
      }
      return template.before + middle + template.after
    }

    func head(_ numbers: [Int: Int]) -> String {
      let start = label.map { DewSnapshot.quote($0) } ?? ""
      guard let item else { return start.isEmpty ? "…" : start }
      if isText {
        let kind = start.isEmpty ? (item.kind == .heading ? "h\(item.level ?? 2)" : "text") : start
        return name.map { kind + " " + DewSnapshot.quote($0.before + "{}" + $0.after) } ?? kind
      }
      var text = (start.isEmpty ? "" : start + " ") + item.role
      if let name { text += " " + DewSnapshot.quote(Self.said(name, numbers, own: "{}")) }
      if sameValue, let value = item.value { text += " = " + DewSnapshot.quote(value) }
      if let url { text += " → " + Self.said(url, numbers, own: "*") }
      if sameStates, !item.states.isEmpty { text += " (" + item.states.joined(separator: ", ") + ")" }
      if sameOptions, let options = item.options, !options.isEmpty || item.moreOptions > 0 { text += " options: " + DewSnapshot.optionsText(options, more: item.moreOptions, inRow: true) }
      return text
    }

    func cell(_ row: Int, _ others: [Column]) -> String {
      let items = cells[row]
      guard item != nil, let item = items.first else { return items.map(Self.whole).joined(separator: " ") }
      if isText { return Self.bare(name.map { String(item.name.dropFirst($0.before.count).dropLast($0.after.count)) } ?? item.name, states: false) + DewSnapshot.more(item.clipped) }
      var text = item.ref.map { "@\($0)" } ?? item.role
      if let name {
        // What the head says is this one's, or it says its own.
        let whole: String? = switch name.middle {
        case .none: name.before
        case .column(let other): others[other].cells[row].first.map { name.before + $0.name + name.after }
        default: nil
        }
        if name.middle == .cell { text += " " + Self.bare(String(item.name.dropFirst(name.before.count).dropLast(name.after.count))) }
        else if whole != item.name { text += " " + (item.name.isEmpty ? "\"\"" : Self.bare(item.name)) }
      } else if !item.name.isEmpty { text += " " + Self.bare(item.name) }
      text += DewSnapshot.more(item.clipped)
      if !sameValue, let value = item.value { text += " = " + DewSnapshot.quote(value) + DewSnapshot.more(item.valueClipped) }
      if let address = item.url, !address.isEmpty {
        if url == nil { text += " → " + address }
        else if url!.middle == .cell { text += " → " + middle(of: address, item.name) }
        else if url!.middle == .none, Self.filled(url!.before, item.name) != address { text += " → " + address }
      }
      if !sameStates, !item.states.isEmpty { text += " (" + item.states.joined(separator: ", ") + ")" }
      if item.ref == nil, let point = item.point, point.count == 2 { text += " at \(point[0]),\(point[1])" }
      if !sameOptions, let options = item.options, !options.isEmpty || item.moreOptions > 0 { text += " options: " + DewSnapshot.optionsText(options, more: item.moreOptions, inRow: true) }
      return text
    }

    /// The part of an address the head leaves to the cell.
    func middle(of address: String, _ name: String) -> String {
      String(address.dropFirst(Self.filled(url!.before, name).count).dropLast(Self.filled(url!.after, name).count))
    }
    static func filled(_ part: String, _ name: String) -> String {
      Form.allCases.reduce(part) { $0.replacingOccurrences(of: "{\($1.rawValue)}", with: $1.of(name)) }
    }

    /// An item in a cell of several, or in a column of mixed ones: as on a line of its own.
    static func whole(_ item: Item) -> String { DewSnapshot.line(item, inRow: true) }

    static func endsLikeStates(_ words: String) -> Bool {
      guard let open = words.lastIndex(of: "(") else { return true }
      return words[words.index(after: open)...].first?.isLetter ?? true
    }

    /// Page words in a cell: quoted when they could pass for what's around them.
    /// `states`: states can follow them, "(disabled)", so words that end like one are quoted.
    static func bare(_ words: String, states: Bool = true) -> String {
      guard let first = words.first, let last = words.last else { return "" }
      let plain = first != "@" && first != "\"" && first != "|" && first != "(" && first != "=" && first != "→" && !(states && last == ")" && endsLikeStates(words)) && last != "|" && last != "\\"
        && first != " " && last != " " && !words.hasSuffix(DewSnapshot.moreEnd)
        && !words.contains(" | ") && !words.contains(" → ") && !words.contains(" = \"") && !words.contains(" options: ")
        && !words.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x85 || $0.value == 0x2028 || $0.value == 0x2029 }
      return plain ? words : DewSnapshot.quote(words)
    }
  }
}

extension String {
  func replacingFirst(_ part: String, with new: String) -> String {
    guard let range = range(of: part) else { return self }
    return replacingCharacters(in: range, with: new)
  }
}

extension DewSnapshot {
  /// Lines under each other. A blank one ends rows that a line starting like a row's comes after.
  static func joined(_ lines: [Line]) -> String {
    var out = "", rows: Int?
    for (index, line) in lines.enumerated() {
      if index > 0 { out += "\n" }
      if let rows, line.rows != rows, let first = line.text.first, first == "@" || first == "\"" { out += "\n" }
      out += line.text
      rows = line.rows
    }
    return out
  }

  /// The part of the page that holds ref `@n`, alone and with nothing folded: the menu or footer it's in, else the
  /// innermost part around it. Nil when the page has no such ref, or it's in no part.
  public func part(holding ref: Int) -> DewSnapshot? {
    guard let at = items.firstIndex(where: { $0.ref == ref }) else { return nil }
    var around: [Int] = [], depth = items[at].depth
    for index in items[..<at].indices.reversed() where items[index].depth < depth {
      depth = items[index].depth
      if items[index].kind == .landmark { around.append(index) }
    }
    guard let start = around.last(where: { LineMaker.isMenu(items[$0]) }) ?? around.first else { return nil }
    var part = self
    part.items = ([start] + LineMaker.holds(items[...], start)).map { index in
      var item = items[index]
      item.depth -= items[start].depth
      return item
    }
    part.part = Self.line(items[start])
    part.textsLost = 0
    part.closedBoxes = 0
    return part
  }
}
