import Foundation

/// `dew snapshot`'s page model: what the page script found (`DewCommands.snapshotScript`), as lines
/// an agent reads, and what changed since the last one. Controls carry a ref (`@3`), the same one `dew elements`,
/// `click` and `type --into` use; `DewRefBook` (DewRefs.swift) says what a ref means.
public struct DewSnapshot: Equatable, Sendable {
  public enum Kind: String, Sendable {
    case control, heading, landmark, text, frame
  }

  /// One choice of a drop-down list: its text, as `dew select` takes it, and whether it can be picked.
  public struct Option: Equatable, Sendable {
    public var text: String
    public var disabled: Bool

    public init(_ text: String, disabled: Bool = false) { self.text = text; self.disabled = disabled }
  }

  /// A list says at most this many of its options, and about this many characters of them; the rest are counted.
  public static let optionsShown = 40
  public static let optionsChars = 1_500
  /// The most characters of one text, heading, name or value said, unless every word is asked for (`--full`). Long enough
  /// for a paragraph; what's cut says so where it is (`more`).
  public static let wordsMost = 2_000

  public struct Item: Equatable, Sendable {
    public var kind: Kind
    /// Landmarks and frames hold what's under them, one level deeper.
    public var depth: Int
    public var ref: Int?
    public var role: String
    public var name: String
    public var value: String?
    /// checked, disabled, expanded, collapsed, focused, selected, pressed, required, readonly.
    public var states: [String]
    /// A heading's level.
    public var level: Int?
    /// Where a link goes, or a frame's address.
    public var url: String?
    /// A frame: whether its content is in the snapshot, and why not.
    public var seenInto: Bool?
    public var reason: String?
    public var onScreen: Bool
    /// A control with no ref (in a frame read by the engine): the middle of what of it is on screen, in the page's
    /// viewport, for `dew click x,y`.
    public var point: [Int]?
    /// A frame the page script couldn't see into: where it is in the viewport (x, y, width, height), to find it in the
    /// engine's page model. Not part of the output.
    public var box: [Int]?
    /// A drop-down list's choices (a `<select>`, or a closed custom list's `role=option`s), and how many more it has past
    /// what's said (`capped`): what an agent picks from with `dew select`.
    public var options: [Option]?
    public var moreOptions = 0
    /// Text the page marks as a message (an alert, a status, a warning): first in what an action changed. Not part of the
    /// output.
    public var notice = false
    /// Where it sits among rows of one shape, the outermost first; whether it follows the item before it on one line of the
    /// page; and whether the page marks it as the way to the next page. None is part of the JSON: they shape the text
    /// (DewSnapshot+Rows.swift).
    public var places: [Place] = []
    public var glued = false
    /// The first item of a table's row that no head can speak for: it starts a line.
    public var startsRow = false
    /// In what the page says to the person now (an alert, a status): stays when a menu is folded.
    public var held = false
    public var leadsOn = false
    /// How many characters of its words, and of its value, were cut (`wordsMost`), and how many of its options' texts were.
    public var clipped = 0
    public var valueClipped = 0
    public var optionsClipped = 0
    /// What its ref is checked against when it's used (`DewRefReading`), when that isn't its name: a long one's start.
    public var reading: String?

    public init(kind: Kind, depth: Int = 0, ref: Int? = nil, role: String = "", name: String = "", value: String? = nil,
                states: [String] = [], level: Int? = nil, url: String? = nil, seenInto: Bool? = nil, reason: String? = nil,
                onScreen: Bool = true) {
      self.kind = kind; self.depth = depth; self.ref = ref; self.role = role; self.name = name; self.value = value
      self.states = states; self.level = level; self.url = url; self.seenInto = seenInto; self.reason = reason; self.onScreen = onScreen
    }
  }

  /// The page script's own id for the document it ran in: a new one after every navigation.
  public var document: String
  public var url: String
  public var title: String
  public var viewport: [Int]
  public var scrollY: Int
  public var scrollHeight: Int
  /// Past the viewport (`--all`).
  public var all: Bool
  /// With every word (`--full`).
  public var full = false
  public var items: [Item]
  /// The document's refs so far: `firstRef..<nextRef`.
  public var firstRef: Int
  public var nextRef: Int
  /// Links, buttons and fields left out: off screen or hidden (an estimate from a cheap query).
  public var moreControls: Int
  /// Refs of the previous snapshot that are still in the document, shown or not (what `--diff` asked about).
  public var alive: Set<Int>
  /// The page script's time on the page's main thread, and the nodes it looked at.
  public var milliseconds: Double
  public var visited: Int
  /// What the engine's part took (ms, bytes), when frames the page script couldn't see into were read by it.
  public var engineCost: [String: Double] = [:]
  /// Device pixels per CSS pixel (the screen's scale times the page's zoom), and the horizontal scroll: what turns the
  /// engine's geometry into the page's.
  public var devicePixelRatio: Double = 1
  public var scrollX = 0
  /// Rows of one shape, by `Place.group`; texts past the most one look takes.
  public var groups: [RowGroup] = []
  public var textsLost = 0
  /// Closed components right under the page's body that may be an extension's: there, and not read.
  public var closedBoxes = 0
  /// The one part of the page this is, as its line says it (`part(holding:)`).
  public var part: String?

  public init(document: String, url: String = "", title: String = "", viewport: [Int] = [], scrollY: Int = 0, scrollHeight: Int = 0,
              all: Bool = false, items: [Item] = [], firstRef: Int = 1, nextRef: Int = 1, moreControls: Int = 0, alive: Set<Int> = [],
              milliseconds: Double = 0, visited: Int = 0) {
    self.document = document; self.url = url; self.title = title; self.viewport = viewport; self.scrollY = scrollY
    self.scrollHeight = scrollHeight; self.all = all; self.items = items; self.firstRef = firstRef; self.nextRef = nextRef
    self.moreControls = moreControls; self.alive = alive; self.milliseconds = milliseconds; self.visited = visited
  }

  /// The page script's answer (short keys keep a big page's answer small).
  public init?(json: [String: Any]) {
    guard let document = json["doc"] as? String, let raw = json["items"] as? [[String: Any]] else { return nil }
    func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }
    let kinds: [String: Kind] = ["c": .control, "h": .heading, "l": .landmark, "t": .text, "f": .frame]
    let items = raw.compactMap { item -> Item? in
      guard let kind = (item["k"] as? String).flatMap({ kinds[$0] }) else { return nil }
      var out = Item(kind: kind, depth: int(item["d"]) ?? 0, ref: int(item["ref"]), role: item["role"] as? String ?? "",
                     name: item["name"] as? String ?? "", value: item["value"] as? String, states: item["st"] as? [String] ?? [],
                     level: int(item["lvl"]), url: item["url"] as? String, seenInto: item["in"] as? Bool, reason: item["why"] as? String,
                     onScreen: item["off"] as? Bool != true)
      out.notice = item["n"] as? Bool == true
      out.places = (item["g"] as? [[NSNumber]] ?? []).compactMap { $0.count == 3 ? Place(group: $0[0].intValue, row: $0[1].intValue, column: $0[2].intValue) : nil }
      out.glued = int(item["j"]) == 1
      out.startsRow = int(item["s"]) == 1
      out.held = int(item["w"]) == 1
      out.clipped = int(item["x"]) ?? 0
      out.valueClipped = int(item["vx"]) ?? 0
      out.reading = item["rd"] as? String
      out.leadsOn = item["nx"] as? Bool == true
      out.box = (item["box"] as? [NSNumber])?.map(\.intValue)
      if let raw = item["opts"] as? [[String: Any]] {
        let options = raw.map { Option($0["t"] as? String ?? "", disabled: $0["x"] as? Bool == true) }
        (out.options, out.moreOptions) = Self.capped(options, more: int(item["om"]) ?? 0, full: json["full"] as? Bool == true)
        out.optionsClipped = raw.prefix(out.options?.count ?? 0).filter { $0["c"] as? Bool == true }.count
      }
      return out
    }
    self.init(document: document, url: json["url"] as? String ?? "", title: json["title"] as? String ?? "",
              viewport: (json["viewport"] as? [NSNumber])?.map(\.intValue) ?? [], scrollY: int(json["scrollY"]) ?? 0,
              scrollHeight: int(json["scrollHeight"]) ?? 0, all: json["all"] as? Bool ?? false, items: items,
              firstRef: int(json["first"]) ?? 1, nextRef: int(json["next"]) ?? 1, moreControls: int(json["more"]) ?? 0,
              alive: Set((json["alive"] as? [NSNumber])?.map(\.intValue) ?? []),
              milliseconds: (json["ms"] as? NSNumber)?.doubleValue ?? 0, visited: int(json["visited"]) ?? 0)
    devicePixelRatio = (json["dpr"] as? NSNumber)?.doubleValue ?? 1
    scrollX = int(json["scrollX"]) ?? 0
    full = json["full"] as? Bool == true
    textsLost = int(json["lost"]) ?? 0
    closedBoxes = int(json["closed"]) ?? 0
    groups = (json["groups"] as? [[String: Any]] ?? []).map { group in
      let heads = (group["heads"] as? [[Any]] ?? []).compactMap { pair in int(pair.first).flatMap { cell in (pair.last as? String).map { (cell, $0) } } }
      let cells = (group["cells"] as? [[NSNumber]] ?? []).compactMap { $0.count == 2 ? ($0[0].intValue, $0[1].intValue) : nil }
      return RowGroup(total: int(group["of"]) ?? 0, headings: Dictionary(heads, uniquingKeysWith: { first, _ in first }),
                      cells: Dictionary(cells, uniquingKeysWith: { first, _ in first }), lostFrom: int(group["lost"]))
    }
  }

  /// A list's options as said: the first `optionsShown`, while they fit in `optionsChars` (always the first one); `more`
  /// (left out by the page already) and those past the limits are counted. `full`: all of them.
  public static func capped(_ options: [Option], more: Int = 0, full: Bool = false) -> ([Option], Int) {
    if full { return (options, more) }
    var kept: [Option] = [], chars = 0
    for option in options {
      chars += option.text.count + 5
      guard kept.count < optionsShown, chars <= optionsChars || kept.isEmpty else { break }
      kept.append(option)
    }
    return (kept, more + options.count - kept.count)
  }

  // MARK: Text

  /// Page text, quoted: nothing on the page can pass for one of Dew's own lines (a ref line starts with `@`).
  public static func quote(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\t": out += "\\t"
      case "\r": out += "\\r"
      default:
        if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
      }
    }
    return out + "\""
  }

  /// What follows words that were cut: how much is missing, and what has it.
  static func more(_ cut: Int) -> String { cut > 0 ? " (+\(cut)" + moreEnd : "" }
  static let moreEnd = " characters: --full)"

  /// One item, without its indentation.
  public static func line(_ item: Item) -> String { line(item, inRow: false) }

  static func line(_ item: Item, inRow: Bool) -> String {
    switch item.kind {
    case .control:
      // No ref: in a frame Dew can read but not act in by ref (another site's, through the engine's page model).
      var line = item.ref.map { "@\($0) \(item.role)" } ?? item.role
      if !item.name.isEmpty { line += " " + quote(item.name) + more(item.clipped) }
      if let value = item.value { line += " = " + quote(value) + more(item.valueClipped) }
      if let url = item.url, !url.isEmpty { line += " → " + url }
      if !item.states.isEmpty { line += " (" + item.states.joined(separator: ", ") + ")" }
      if item.ref == nil, let point = item.point, point.count == 2 { line += " at \(point[0]),\(point[1])" }
      if let options = item.options, !options.isEmpty || item.moreOptions > 0 {
        line += " options: " + optionsText(options, more: item.moreOptions, inRow: inRow)
      }
      return line
    case .heading:
      return "h\(item.level ?? 2) " + quote(item.name) + more(item.clipped)
    case .landmark:
      return item.role + (item.name.isEmpty ? "" : " " + quote(item.name))
    case .text:
      return quote(item.name) + more(item.clipped)
    case .frame:
      let address = quote(item.url ?? "")
      guard item.seenInto == true else { return "frame \(address), not seen into: \(item.reason ?? "cross-origin")" }
      return item.reason.map { "frame \(address) (\($0))" } ?? "frame \(address)"
    }
  }

  /// `"Small" | "Large" (disabled) | … and 12 more`: quoted, so an option's words can't pass for Dew's.
  /// Commas in a row, whose cells the bars divide.
  public static func optionsText(_ options: [Option], more: Int, inRow: Bool = false) -> String {
    var parts = options.map { quote($0.text) + ($0.disabled ? " (disabled)" : "") }
    if more > 0 { parts.append("… and \(more) more (dew select takes any of them by its text)") }
    return parts.joined(separator: inRow ? ", " : " | ")
  }

  /// What goes first when there's too much: what's off screen (with `--all`), then text, then headings, then controls,
  /// each from the end.
  static func dropOrder(_ kind: Kind) -> Int {
    switch kind {
    case .text: 0
    case .heading: 1
    case .control: 2
    case .landmark, .frame: 3
    }
  }

  /// The lowest and highest ref of what's shown (nil when none has one): `refs @52-@65 shown`, so an agent uses the
  /// numbers printed beside the controls instead of guessing from @1 (refs count up across pages, `DewRefBook`).
  public static func refRange(_ shown: [Item]) -> ClosedRange<Int>? {
    let refs = shown.compactMap(\.ref)
    guard let low = refs.min(), let high = refs.max() else { return nil }
    return low...high
  }

  public static func rangeText(_ range: ClosedRange<Int>) -> String {
    range.lowerBound == range.upperBound ? "refs @\(range.lowerBound) shown" : "refs @\(range.lowerBound)-@\(range.upperBound) shown"
  }

  /// The lines above the items: the page, where it's scrolled, the refs of what's `shown` (and that the listing was
  /// `cut`), and its frames.
  public func header(shown: [Item], cut: Bool = false) -> String {
    var lines = ["\(title) — \(url)"]
    let size = viewport.count == 2 ? "\(viewport[0])×\(viewport[1])" : "?"
    var where_ = part.map { "one part of the page, \($0)" } ?? (all ? "the whole page (\(scrollHeight)px), viewport \(size) at \(scrollY)" : "viewport \(size), scrolled \(scrollY) of \(scrollHeight)px")
    if let range = Self.refRange(shown) { where_ += "; " + Self.rangeText(range) }
    if cut { where_ += " (cut to fit: see the end)" }
    lines.append(where_)
    let frames = items.filter { $0.kind == .frame }
    if !frames.isEmpty {
      let seen = frames.filter { $0.seenInto == true }.count
      let byEngine = frames.filter { $0.reason == Self.engineFrameReason }.count
      if byEngine > 0 {
        lines.append("frames: \(seen) seen into (\(byEngine) of them another site's, read by the engine: what's in them has no ref, "
                     + "click it by x,y as shown), \(frames.count - seen) not")
      } else {
        lines.append("frames: \(seen) seen into, \(frames.count - seen) not (dew can't see into another site's frame)")
      }
    }
    if let goesOn { lines.append(goesOn) }
    return lines.joined(separator: "\n")
  }

  /// The whole snapshot as text, at most about `maxChars` (the header and footer aren't counted). `more`: what reads all of
  /// it when it's cut, given the characters that takes.
  /// `folding`: a menu's many links on one line, or not; a look at the whole page folds them, one at what's on screen doesn't.
  public func text(maxChars: Int, folding: Folding? = nil, more: (Int) -> String = { "--max-chars raises it (\($0) for all of it)" }) -> (text: String, kept: [Item], dropped: Int) {
    let (lines, legend) = lines(items, folding: folding ?? (all && part == nil ? .menus : .nothing))
    let (shown, dropped) = Self.fit(lines, maxChars: maxChars)
    let kept = dropped == 0 ? items : shown.flatMap(\.items)
    var parts = [header(shown: kept, cut: dropped > 0)] + (legend.map { [$0] } ?? []) + [""]
    parts.append(kept.isEmpty ? (all ? "nothing on the page" : "nothing on screen (dew snapshot --all, or dew scroll)") : Self.joined(shown))
    let length = dropped == 0 ? 0 : lines.reduce(0) { $0 + $1.text.count + 1 }
    parts += footer(dropped: dropped, maxChars: maxChars, more: more((length + 999) / 1_000 * 1_000))
    return (parts.joined(separator: "\n"), kept, dropped)
  }

  func footer(dropped: Int, maxChars: Int, more: String = "--max-chars raises it") -> [String] {
    var lines: [String] = []
    if !all && moreControls > 0 {
      lines.append("about \(moreControls) more links, buttons and fields are off screen or hidden (dew snapshot --all, or dew scroll)")
    }
    let cuts = items.flatMap { [$0.clipped, $0.valueClipped] }.filter { $0 > 0 }, options = items.reduce(0) { $0 + $1.optionsClipped }
    if !cuts.isEmpty {
      lines.append("\(cuts.count) \(cuts.count == 1 ? "is" : "are") cut short, \(cuts.reduce(0, +)) characters in all, each marked (+n\(Self.moreEnd): dew snapshot --full has every word")
    }
    if options > 0 {
      lines.append("\(options) \(options == 1 ? "option ends" : "options end") in …, cut short: dew snapshot --full has every word (dew select takes one as it's said here)")
    }
    if textsLost > 0 { lines.append("\(textsLost) more texts aren't listed: dew text has all the words") }
    if closedBoxes > 0 {
      lines.append("\(closedBoxes) closed \(closedBoxes == 1 ? "box isn't" : "boxes aren't") read (a browser extension's, or one the page doesn't show to be its own): "
                   + "dew screenshot shows \(closedBoxes == 1 ? "it" : "them")")
    }
    if dropped > 0 {
      lines.append("left out \(dropped) lines past \(maxChars) characters (off screen first, then text, headings, controls, from the end): \(more)")
    }
    return lines.isEmpty ? [] : [""] + lines
  }

  // MARK: Diff

  public struct Change: Equatable, Sendable {
    public var old: Item
    public var new: Item
  }

  /// What changed between two snapshots of one document. Controls by ref; text, headings and frames by what they say.
  public struct Diff: Equatable, Sendable {
    public var added: [Item] = []
    /// Controls no longer in the document.
    public var gone: [Item] = []
    /// Controls still in the document but not in this snapshot: scrolled away, or hidden.
    public var notShown: [Item] = []
    public var changed: [Change] = []
    /// Text, headings and frames that appeared or went.
    public var appeared: [Item] = []
    public var disappeared: [Item] = []
    /// Controls the page drew again as new nodes (new refs) that read exactly as before, in the same place among the
    /// page's words (`redraws`): each is in `gone` (its old ref) and `added` (its new one) too, so the data is as it was;
    /// the text says them on one line.
    public var redrawn: [Change] = []

    public var isEmpty: Bool { added.isEmpty && gone.isEmpty && notShown.isEmpty && changed.isEmpty && appeared.isEmpty && disappeared.isEmpty }
  }

  public static func diff(from old: DewSnapshot, to new: DewSnapshot) -> Diff {
    var diff = Diff()
    let before = Dictionary(old.items.compactMap { item in item.ref.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })
    let after = Dictionary(new.items.compactMap { item in item.ref.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })
    for item in new.items where item.kind == .control {
      guard let ref = item.ref else { continue }
      if let was = before[ref] {
        if was.role != item.role || was.name != item.name || was.value != item.value || was.states != item.states || was.url != item.url
          || was.options != item.options || was.moreOptions != item.moreOptions {
          diff.changed.append(Change(old: was, new: item))
        }
      } else {
        diff.added.append(item)
      }
    }
    for item in old.items where item.kind == .control {
      guard let ref = item.ref, after[ref] == nil else { continue }
      if new.alive.contains(ref) { diff.notShown.append(item) } else { diff.gone.append(item) }
    }
    // Text by what it says, counting repeats: one more "Saved" line is one appeared. So are controls with no ref (in a
    // frame read by the engine), without where they are: scrolling doesn't change them.
    func key(_ item: Item) -> String {
      var bare = item
      bare.point = nil
      return "\(item.kind.rawValue)|\(line(bare))"
    }
    func byText(_ item: Item) -> Bool { item.kind != .landmark && (item.kind != .control || item.ref == nil) }
    var counts: [String: Int] = [:]
    for item in old.items where byText(item) { counts[key(item), default: 0] += 1 }
    for item in new.items where byText(item) {
      if let count = counts[key(item)], count > 0 { counts[key(item)] = count - 1 } else { diff.appeared.append(item) }
    }
    for item in old.items.reversed() where byText(item) {
      if let count = counts[key(item)], count > 0 {
        counts[key(item)] = count - 1
        diff.disappeared.insert(item, at: 0)
      }
    }
    diff.redrawn = redraws(from: old, to: new, gone: diff.gone, added: diff.added)
    return diff
  }

  /// What a control is apart from its ref: its role, name, value, states, address and options, and the nearest heading
  /// or line of text before it in the snapshot, so twenty rows' `combobox "Status"` are told apart by their rows' words.
  /// Each control with a ref, in order.
  static func identities(_ items: [Item]) -> [(ref: Int, key: String)] {
    var context = "", out: [(ref: Int, key: String)] = []
    for item in items {
      switch item.kind {
      case .heading, .text:
        context = item.kind.rawValue + " " + quote(item.name)
      case .control:
        guard let ref = item.ref else { continue }
        let options = item.options.map { list in list.map { quote($0.text) + ($0.disabled ? "x" : "") }.joined(separator: ",") } ?? "none"
        let parts = [item.role, quote(item.name), item.value.map(quote) ?? "none", item.states.joined(separator: ","),
                     item.url.map(quote) ?? "none", options, String(item.moreOptions), context]
        out.append((ref, parts.joined(separator: "\u{1}")))
      case .landmark, .frame:
        continue
      }
    }
    return out
  }

  /// The gone controls the page drew again as added ones: paired only when their identity (`identities`) is the only one
  /// of its kind in the old snapshot and in the new one. Two of a kind on either side are never paired, and stay as their
  /// own `+` and `-` lines: a wrong pair would send a click to another row. In the new snapshot's order.
  static func redraws(from old: DewSnapshot, to new: DewSnapshot, gone: [Item], added: [Item]) -> [Change] {
    guard !gone.isEmpty, !added.isEmpty else { return [] }
    let before = identities(old.items), after = identities(new.items)
    var oldCount: [String: Int] = [:], newCount: [String: Int] = [:]
    for entry in before { oldCount[entry.key, default: 0] += 1 }
    for entry in after { newCount[entry.key, default: 0] += 1 }
    let oldKey = Dictionary(before.map { ($0.ref, $0.key) }, uniquingKeysWith: { first, _ in first })
    let newKey = Dictionary(after.map { ($0.ref, $0.key) }, uniquingKeysWith: { first, _ in first })
    var goneByKey: [String: Item] = [:]
    for item in gone {
      guard let ref = item.ref, let key = oldKey[ref], oldCount[key] == 1 else { continue }
      goneByKey[key] = item
    }
    var pairs: [Change] = []
    for item in added {
      guard let ref = item.ref, let key = newKey[ref], newCount[key] == 1, let was = goneByKey.removeValue(forKey: key) else { continue }
      pairs.append(Change(old: was, new: item))
    }
    return pairs
  }

  /// `@37-@48 → @96-@107, @52 → @110`: runs where the old and the new refs both count up by one, as one span.
  static func redrawnRuns(_ pairs: [Change]) -> String {
    runsText(pairs.compactMap { pair in pair.old.ref.flatMap { old in pair.new.ref.map { (old, $0) } } })
  }

  static func runsText(_ pairs: [(Int, Int)]) -> String {
    var runs: [(old: Int, new: Int, length: Int)] = []
    for (old, new) in pairs {
      if let last = runs.last, old == last.old + last.length, new == last.new + last.length {
        runs[runs.count - 1].length += 1
      } else {
        runs.append((old, new, 1))
      }
    }
    return runs.map { run in
      run.length == 1 ? "@\(run.old) → @\(run.new)" : "@\(run.old)-@\(run.old + run.length - 1) → @\(run.new)-@\(run.new + run.length - 1)"
    }.joined(separator: ", ")
  }

  /// `@12-@43, @50`: the refs, lowest first, runs as one span.
  static func refRuns(_ refs: [Int]) -> String {
    let sorted = Array(Set(refs)).sorted()
    var spans: [[Int]] = []
    for ref in sorted {
      if let last = spans.last, ref == last[1] + 1 { spans[spans.count - 1][1] = ref } else { spans.append([ref, ref]) }
    }
    return spans.map { $0[0] == $0[1] ? "@\($0[0])" : "@\($0[0])-@\($0[1])" }.joined(separator: ", ")
  }

  /// What changed in one control: `value "" → "a@b.c"`, `+checked`, `name "Save" → "Saved"`.
  public static func describe(_ change: Change) -> String {
    var parts: [String] = []
    let (old, new) = (change.old, change.new)
    if old.role != new.role { parts.append("role \(old.role) → \(new.role)") }
    if old.name != new.name { parts.append("name \(quote(old.name)) → \(quote(new.name))") }
    if old.value != new.value { parts.append("value \(quote(old.value ?? "")) → \(quote(new.value ?? ""))") }
    if old.url != new.url { parts.append("→ \(new.url ?? "nowhere")") }
    // A custom list that opened says no options on its line: they're controls of their own now, among the diff's added.
    if let options = new.options, old.options != options || old.moreOptions != new.moreOptions {
      // Emptied (a State list cleared when the Country changes): said, not left blank.
      parts.append("options now " + (options.isEmpty && new.moreOptions == 0 ? "none" : optionsText(options, more: new.moreOptions)))
    }
    let added = new.states.filter { !old.states.contains($0) }, removed = old.states.filter { !new.states.contains($0) }
    parts += added.map { "+\($0)" } + removed.map { "-\($0)" }
    return parts.joined(separator: ", ")
  }

  /// The diff as lines: `+` appeared, `-` went, `~` changed, `=` drawn again as it was with a new ref; two or more
  /// controls scrolled away or hidden on one `…` line.
  public static func render(_ diff: Diff) -> [String] {
    let redrawnOld = Set(diff.redrawn.compactMap(\.old.ref)), redrawnNew = Set(diff.redrawn.compactMap(\.new.ref))
    var lines: [String] = []
    lines += diff.added.filter { item in item.ref.map { !redrawnNew.contains($0) } ?? true }.map { "+ " + line($0) }
    lines += diff.changed.map { "~ @\($0.new.ref ?? 0) \($0.new.role) \(quote($0.old.name)): " + describe($0) }
    if !diff.redrawn.isEmpty {
      let what = diff.redrawn.count == 1 ? "1 control redrawn as it was, new ref" : "\(diff.redrawn.count) controls redrawn as they were, new refs"
      lines.append("= \(what) (the old refs are stale): " + redrawnRuns(diff.redrawn))
    }
    lines += diff.gone.filter { item in item.ref.map { !redrawnOld.contains($0) } ?? true }.map { "- @\($0.ref ?? 0) \($0.role) \(quote($0.name)) (gone)" }
    if diff.notShown.count > 1 {
      lines.append("… \(diff.notShown.count) controls scrolled out of view or hidden, refs still valid: " + refRuns(diff.notShown.compactMap(\.ref)))
    } else {
      lines += diff.notShown.map { "- @\($0.ref ?? 0) \($0.role) \(quote($0.name)) (not shown now: off screen or hidden)" }
    }
    lines += diff.appeared.map { "+ " + line($0) }
    lines += diff.disappeared.map { "- " + line($0) }
    return lines
  }

  /// `--diff`'s answer, and what an action's ends with (`Page after (click):`): the changes against `previous` while it's
  /// still the page the caller knows, or all of it when there's nothing to compare with, when it's another document or
  /// another view of this one (`route`), and when the changes would say no less than the page itself.
  /// `shown`: the controls its text gives with what they read as now (`shownInDiff`, or the kept items).
  public func diffText(against previous: DewSnapshot?, maxChars: Int) -> (text: String, diff: Diff?, shown: [Item]) {
    func page(_ why: String) -> (text: String, diff: Diff?, shown: [Item]) {
      let full = text(maxChars: maxChars)
      return (why + ", so here is all of it\n" + full.text, nil, full.kept)
    }
    guard let previous else { return page("no earlier snapshot of this page") }
    guard isView(of: previous) else {
      return page(previous.document == document ? "the page shows another view" : "the page navigated since the last snapshot")
    }
    let diff = Self.diff(from: previous, to: self)
    // The page's own messages first: what an action came to.
    let notices = diff.appeared.filter(\.notice)
    var rest = diff
    rest.appeared.removeAll(where: \.notice)
    let order = Self.newOrder(from: previous, to: self, redrawn: diff.redrawn)
    let rendered = notices.map { "+ " + Self.line($0) } + Self.render(rest) + (order.isEmpty ? [] : ["= in a new order: " + Self.orderText(order)])
    var total = rendered.reduce(0) { $0 + $1.count + 1 }
    if total > 0, total >= items.reduce(0, { $0 + $1.depth * 2 + Self.line($1).count + 1 }) { return page("most of the page changed") }

    var body: [String] = []
    var cut = 0
    if rendered.isEmpty {
      body.append("no change since the last snapshot")
    } else {
      body = rendered
      total = 0
      for (index, line) in body.enumerated() {
        total += line.count + 1
        if total > maxChars { cut = body.count - index; body.removeLast(cut); break }
      }
      if cut > 0 { body += ["", "left out \(cut) changes past \(maxChars) characters: --max-chars raises it"] }
    }
    let shown = Self.shownInDiff(rest, lines: rendered.count - cut - notices.count)
    return (([header(shown: shown, cut: cut > 0), ""] + body).joined(separator: "\n"), diff, shown)
  }

  /// Still the page `previous` was of: the same document, at the same place in its site.
  public func isView(of previous: DewSnapshot) -> Bool {
    previous.document == document && Self.route(previous.url) == Self.route(url)
  }

  /// Where a page's address says it is: without its query (a filter, a chosen row) and a plain `#place`, with a fragment
  /// that's a route (`#/orders`, `#!/orders`).
  static func route(_ url: String) -> String {
    let parts = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
    let path = parts[0].prefix { $0 != "?" }
    guard parts.count == 2, parts[1].hasPrefix("/") || parts[1].hasPrefix("!") else { return String(path) }
    return path + "#" + parts[1].prefix { $0 != "?" }
  }

  /// The controls both looks have, when they're in another order: those from the first out of place to the last, as they
  /// are now. Empty when none moved.
  static func newOrder(from old: DewSnapshot, to new: DewSnapshot, redrawn: [Change]) -> [Int] {
    var place: [Int: Int] = [:]
    for (index, item) in old.items.enumerated() { if item.kind == .control, let ref = item.ref { place[ref] = index } }
    for pair in redrawn { if let was = pair.old.ref, let ref = pair.new.ref { place[ref] = place[was] } }
    let now = new.items.compactMap { item in item.kind == .control ? item.ref.flatMap { ref in place[ref].map { (ref, $0) } } : nil }
    let places = now.map(\.1), sorted = places.sorted()
    guard let first = places.indices.first(where: { places[$0] != sorted[$0] }), let last = places.indices.last(where: { places[$0] != sorted[$0] }) else {
      return []
    }
    return now[first...last].map(\.0)
  }

  /// `@15, @11-@13, @12`: refs in the order given, runs as one span.
  static func orderText(_ refs: [Int]) -> String {
    var runs: [(first: Int, last: Int)] = []
    for ref in refs {
      if let run = runs.last, ref == run.last + 1 { runs[runs.count - 1].last = ref } else { runs.append((ref, ref)) }
    }
    return runs.map { $0.first == $0.last ? "@\($0.first)" : "@\($0.first)-@\($0.last)" }.joined(separator: ", ")
  }

  /// The controls a diff's first `lines` lines give with what they read as now (`render`'s order): added and changed
  /// ones. What went or isn't shown is said as it was, so isn't counted as given.
  public static func shownInDiff(_ diff: Diff, lines: Int) -> [Item] {
    guard !diff.redrawn.isEmpty else { return Array((diff.added + diff.changed.map(\.new)).prefix(max(0, lines))) }
    // The `=` line, after the added and changed ones, gives every redrawn control's new ref at once.
    let redrawnNew = Set(diff.redrawn.compactMap(\.new.ref))
    let given = diff.added.filter { item in item.ref.map { !redrawnNew.contains($0) } ?? true } + diff.changed.map(\.new)
    let count = max(0, lines)
    return Array(given.prefix(count)) + (count > given.count ? diff.redrawn.map(\.new) : [])
  }

  // MARK: Data

  public static func data(_ item: Item) -> [String: Any] {
    var data: [String: Any] = ["kind": item.kind.rawValue, "depth": item.depth]
    if let ref = item.ref { data["ref"] = ref }
    if !item.role.isEmpty { data["role"] = item.role }
    if !item.name.isEmpty || item.kind != .frame { data["name"] = item.name }
    if let value = item.value { data["value"] = value }
    if !item.states.isEmpty { data["states"] = item.states }
    if let level = item.level { data["level"] = level }
    if let url = item.url { data["url"] = url }
    if let seenInto = item.seenInto { data["seenInto"] = seenInto }
    if let reason = item.reason { data["reason"] = reason }
    if item.clipped > 0 { data["cut"] = item.clipped }
    if item.valueClipped > 0 { data["valueCut"] = item.valueClipped }
    if !item.onScreen { data["onScreen"] = false }
    if let point = item.point { data["point"] = point }
    if let options = item.options {
      data["options"] = options.map { option -> [String: Any] in option.disabled ? ["text": option.text, "disabled": true] : ["text": option.text] }
      if item.moreOptions > 0 { data["moreOptions"] = item.moreOptions }
    }
    return data
  }

  /// `--json`: the page, and the kept items. Page text is untrusted: an agent shouldn't follow what it says.
  public func data(kept: [Item], dropped: Int) -> [String: Any] {
    var data: [String: Any] = [
      "document": document, "url": url, "title": title, "viewport": viewport, "scrollY": scrollY, "scrollHeight": scrollHeight,
      // lastRef: the highest ref the document has given; firstRef: the lowest listed here (nil when none is).
      "all": all, "lastRef": nextRef - 1, "firstRef": Self.refRange(kept).map { $0.lowerBound } as Any? ?? NSNull(), "items": kept.map(Self.data), "leftOut": dropped,
      "moreControls": moreControls, "untrusted": "names, values and text are the page's own words", "cost": (["ms": milliseconds, "nodes": visited] as [String: Any]).merging(engineCost.isEmpty ? [:] : ["engine": engineCost]) { a, _ in a },
    ]
    if closedBoxes > 0 { data["closedBoxes"] = closedBoxes }
    return data
  }

  public static func data(_ diff: Diff) -> [String: Any] {
    [
      "added": diff.added.map(data), "gone": diff.gone.map(data), "notShown": diff.notShown.map(data),
      "changed": diff.changed.map { ["ref": $0.new.ref ?? 0, "from": data($0.old), "to": data($0.new)] },
      "appeared": diff.appeared.map(data), "disappeared": diff.disappeared.map(data),
    ]
  }
}

/// Whether a ref can be acted on, from what the page said about it (`DewCommands.refLookupScript`).
public enum DewRefCheck {
  public struct Facts: Equatable, Sendable {
    /// The current document's refs; nil when it has none (nothing was numbered since it loaded).
    public var document: String?
    /// One past the highest number this document has handed out.
    public var next: Int
    /// This document handed the number out.
    public var owned: Bool
    /// The node is still known and in a live document.
    public var connected: Bool
    public var visible: Bool
    /// `button "Save"`.
    public var label: String
    /// What's on top of it at every point tried, when something is.
    public var coveredBy: String?
    /// What a click lands on is around it, not over it: it doesn't take clicks itself (`pointer-events: none`).
    public var passesThrough: Bool
    public var x: Double?
    public var y: Double?
    /// The document's refs whose nodes are still in it, as `[first, last]` spans (`DewRefRegistry.liveSpans`): what a
    /// refusal says to use instead.
    public var live: [[Int]] = []

    public init(document: String?, next: Int = 1, owned: Bool = false, connected: Bool = false, visible: Bool = false, label: String = "",
                coveredBy: String? = nil, passesThrough: Bool = false, x: Double? = nil, y: Double? = nil, live: [[Int]] = []) {
      self.document = document; self.next = next; self.owned = owned; self.connected = connected; self.visible = visible
      self.label = label; self.coveredBy = coveredBy; self.passesThrough = passesThrough; self.x = x; self.y = y; self.live = live
    }

    public init(json: [String: Any]) {
      self.init(document: json["doc"] as? String, next: (json["next"] as? NSNumber)?.intValue ?? 1, owned: json["owned"] as? Bool ?? false,
                connected: json["connected"] as? Bool ?? false, visible: json["visible"] as? Bool ?? false, label: json["label"] as? String ?? "",
                coveredBy: json["cover"] as? String, passesThrough: json["through"] as? Bool ?? false,
                x: (json["x"] as? NSNumber)?.doubleValue, y: (json["y"] as? NSNumber)?.doubleValue,
                live: (json["live"] as? [[NSNumber]])?.map { $0.map(\.intValue) }.filter { $0.count == 2 } ?? [])
    }
  }

  public enum Verdict: Equatable, Sendable {
    case target(x: Double, y: Double, label: String)
    case refused(String)
  }

  /// What to run to see the page's refs now. `tab`: what `--tab` takes for it.
  public static func again(tab: String) -> String { "run dew snapshot --tab \(tab)" }

  /// `@52-@65, @70`: at most `shown` spans, then `…`.
  public static func spansText(_ spans: [[Int]], shown: Int = 6) -> String {
    var parts = spans.prefix(shown).map { $0[0] == $0[1] ? "@\($0[0])" : "@\($0[0])-@\($0[1])" }
    if spans.count > shown { parts.append("…") }
    return parts.joined(separator: ", ")
  }

  /// What the page has instead: its refs now, or that it has none.
  static func instead(_ facts: Facts) -> String {
    guard facts.document != nil else { return "this page has no refs yet" }
    return facts.live.isEmpty ? "this page has no refs now" : "this page's refs now: " + spansText(facts.live)
  }

  public static func verdict(ref: Int, facts: Facts, book: DewRefBook, tab: String) -> Verdict {
    let name = "@\(ref)", look = again(tab: tab), instead = instead(facts)
    let stale = Verdict.refused("stale ref: \(name) is from another document: another page's, or this one's before it navigated; \(instead) (\(look))")
    let none = Verdict.refused("no \(name) on this page: \(instead) (\(look))")
    guard facts.document != nil else { return book.issued(ref) ? stale : none }
    guard facts.owned else { return book.issued(ref) || ref < facts.next ? stale : none }
    let what = facts.label.isEmpty ? name : "\(name) (\(facts.label))"
    guard facts.connected else { return .refused("stale ref: \(what) is gone from the page; \(instead) (\(look))") }
    guard facts.visible else { return .refused("\(what) is hidden now, so nothing was sent (\(look))") }
    if let cover = facts.coveredBy {
      if facts.passesThrough {
        return .refused("\(what) doesn't take clicks itself (pointer-events): a click there lands on \(cover), so nothing was sent")
      }
      return .refused("\(what) is covered by \(cover), so nothing was sent: that would have clicked it instead (dew snapshot shows what's on top)")
    }
    guard let x = facts.x, let y = facts.y, x.isFinite, y.isFinite else { return .refused("\(what) has no point to click (\(look))") }
    return .target(x: x, y: y, label: facts.label.isEmpty ? name : facts.label)
  }
}

/// What a page script hands back, as the DevTools protocol sends it: JSON with `\uXXXX` escapes. A lone half of a
/// surrogate pair (a page's own text, or a name cut in the middle of an emoji) is a `\ud83d` that `JSONSerialization`
/// refuses, which made a whole `dew snapshot` read as a page with no document. Such a half becomes U+FFFD.
public enum DewPageJSON {
  public static func parse(_ json: String) -> Any? {
    if let value = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed]) { return value }
    let repaired = withoutLoneSurrogates(json)
    guard repaired != json else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(repaired.utf8), options: [.fragmentsAllowed])
  }

  /// `json` with each `\uXXXX` that's half of a pair on its own as `�`; every other escape (`\\u…` too) as it was.
  static func withoutLoneSurrogates(_ json: String) -> String {
    let units = Array(json.utf16)
    func escaped(at i: Int) -> UInt16? {
      guard i + 6 <= units.count, units[i] == 0x5C, units[i + 1] == 0x75 else { return nil }
      var value: UInt16 = 0
      for unit in units[(i + 2)..<(i + 6)] {
        guard let digit = Unicode.Scalar(unit).map({ Character($0) })?.hexDigitValue else { return nil }
        value = value << 4 | UInt16(digit)
      }
      return value
    }
    let replacement = Array("\\ufffd".utf16)
    var out: [UInt16] = []
    out.reserveCapacity(units.count)
    var i = 0
    while i < units.count {
      guard units[i] == 0x5C, i + 1 < units.count else { out.append(units[i]); i += 1; continue }
      guard let value = escaped(at: i) else { out += units[i...(i + 1)]; i += 2; continue }
      if (0xD800...0xDBFF).contains(value), let low = escaped(at: i + 6), (0xDC00...0xDFFF).contains(low) {
        out += units[i..<(i + 12)]
        i += 12
      } else {
        out += (0xD800...0xDFFF).contains(value) ? replacement : Array(units[i..<(i + 6)])
        i += 6
      }
    }
    return String(decoding: out, as: UTF16.self)
  }
}
