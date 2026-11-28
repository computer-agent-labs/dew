import XCTest

/// The AppKit twin's inventory of clear-glass sites (`MaxGlassClearGlassListTests` for today's app).
/// The twin's glass (`TwinMaxGlassView`, Sources/DewTwin/Support/TwinGlass.swift) is kind
/// `.clear` where it's marked `overDesktop` (or `maxGlassOverDesktop` on a `TwinPanelGlass`) in a window lying over the
/// desktop picture: only its fill is drawn, and whatever Dew draws under it reads through at 35 % (light) / 15 %
/// (dark). That's right only where nothing but the frame (or the desktop) can ever be under it; over Dew's own rows or
/// pages the surface must lay the frame's own picture under itself first (`MaxGlassFrameUnderlay`; the open workspace
/// row) and be clear only where that underlay can show (`MaxGlassFrameUnderlay.canShow`).
///
/// Every site is listed: the file, the type it sits in (`anchor`, nested types joined by "."), and how many sites that type
/// has, each with its reason. A site is any setting of the mark that isn't a literal `false` (a literal `true`, a variable,
/// a condition, written over several lines or not), the mark passed as an argument, or a `.clear` kind made outside the
/// glass's own choice. A new site, even in a file already listed, is a choice made here. On screen the E2E
/// `glass legibility:` table runs in the twin too (`UIGlassLegibilityTests`).
final class MaxGlassClearGlassListTwinTests: XCTestCase {
  struct Place: Hashable, CustomStringConvertible {
    let file: String
    let anchor: String
    var description: String { "\(file) › \(anchor)" }
  }

  /// Sites with only the frame (or the desktop) under their clear glass: how many, and why.
  static let clearOverTheFrame: [Place: (count: Int, why: String)] = [
    Place(file: "DewTwin/Shell/TwinFrameBackground.swift", anchor: "TwinFrameBackground"):
      (2, "the frame itself and its focus glass, the window's bottom layer (today's RootView)"),
    Place(file: "DewTwin/Shell/TwinContentPages.swift", anchor: "TwinIncognitoNewPage"):
      (1, "the incognito new page: the page card's own background, on the frame"),
    Place(file: "DewTwin/Group456/TwinSetupPieces.swift", anchor: "TwinSetupCard"):
      (1, "the setup card is the window, right on the desktop (the shell is hidden under it)"),
    Place(file: "DewTwin/Group456/TwinSignInIntro.swift", anchor: "TwinSignInIntroGlass"):
      (2, "the sign-in card is the window, right on the desktop (its rest and its glass); its dark frost comes in over the"
        + " intro's ripple sheet only during the intro, which stays as it is"),
    Place(file: "DewTwin/Sidebar/TwinUpdateReadyCard.swift", anchor: "TwinEmbossedCard"):
      (2, "the sidebar's embossed cards (update, its restart circle, crash note): laid in the column, they push the list up;"
        + " in a mini-window there's no picture, so live. And over the new page's frosted picture (`overFrostedUnderlay`:"
        + " the Agents hub's cards and chips): the page under it is blurred already, and the"
        + " transcript is masked clear before the composer, so its fill alone (Reduce Transparency keeps the flat colour)"),
    Place(file: "DewTwin/Sidebar/TwinNowPlayingCard.swift", anchor: "TwinNowPlayingCard"):
      (1, "the player card, laid in the column under the list"),
    Place(file: "DewTwin/Group2/TwinWorkspaceRowTitle.swift", anchor: "TwinWorkspaceRowTitle.Bubble"):
      (1, "the workspace title's circle, round its own icon in the title row"),
  ]

  /// Sites that float over Dew's content yet may be clear, because their surface lays the frame's own picture under itself
  /// (`MaxGlassFrameUnderlay()` in the file) and is clear only where it can show (`MaxGlassFrameUnderlay.canShow`).
  static let clearOverItsUnderlay: [Place: (count: Int, why: String)] = [
    Place(file: "DewTwin/Group2/TwinWorkspaceRowView.swift", anchor: "TwinWorkspaceRowView.RestBackground"):
      (1, "the open workspace row at rest, over the page rows (its drip's material is a fill over the same underlay)"),
  ]

  /// The glass's own machinery: not a surface, each read for what it passes on.
  static let machinery: [Place: (count: Int, why: String)] = [
    Place(file: "DewTwin/Support/TwinGlass.swift", anchor: "TwinMaxGlassView"):
      (3, "the choice itself (`wanted`): no glass for --dew-glass=off, clear for a marked glass in a backed window, and clear"
        + " on a picture the page has already frosted (`overFrostedUnderlay`) unless Reduce Transparency is on"),
    Place(file: "DewTwin/Shell/TwinPanelGlass.swift", anchor: "TwinPanelGlass"):
      (1, "passes the panel's own maxGlassOverDesktop to its glass: its sites are the maxGlassOverDesktop sites listed here"),
  ]

  static var sources: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources")
  }

  func testEveryTwinClearGlassSiteIsListedWithItsReason() throws {
    var found: [Place: Int] = [:]
    var texts: [String: String] = [:]
    let root = Self.sources.standardizedFileURL.path + "/"
    var files: [URL] = []
    for folder in ["DewTwin", "DewTwinCore"] {
      let url = Self.sources.appendingPathComponent(folder)
      files += FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    }
    XCTAssertFalse(files.isEmpty, "the twin's sources are readable from the test")
    for file in files where file.pathExtension == "swift" {
      let text = try String(contentsOf: file, encoding: .utf8)
      let name = file.standardizedFileURL.path.replacingOccurrences(of: root, with: "")
      texts[name] = text
      for site in TwinClearGlassScan.sites(in: text) { found[Place(file: name, anchor: site.anchor), default: 0] += 1 }
    }
    let listed = Self.clearOverTheFrame.merging(Self.clearOverItsUnderlay) { a, _ in a }.merging(Self.machinery) { a, _ in a }
    for (place, count) in found.sorted(by: { $0.key.description < $1.key.description }) {
      guard let entry = listed[place] else {
        XCTFail("\(place) makes the twin's glass clear (\(count) site(s)): add it to clearOverTheFrame only if nothing but the "
                + "frame can ever be under it, else leave the glass live (glass on glass) or lay a MaxGlassFrameUnderlay under "
                + "it and add it to clearOverItsUnderlay, and add the surface to the E2E glass legibility table")
        continue
      }
      XCTAssertEqual(count, entry.count, "\(place): \(count) clear-glass sites, \(entry.count) listed (\(entry.why)); a new one "
                     + "is a choice made in this list")
    }
    for place in listed.keys.sorted(by: { $0.description < $1.description }) where found[place] == nil {
      XCTFail("\(place) no longer makes clear glass: take it out of the twin's list")
    }
    for place in Self.clearOverItsUnderlay.keys.sorted(by: { $0.description < $1.description }) {
      let text = TwinClearGlassScan.stripped(texts[place.file] ?? "")
      XCTAssertTrue(text.contains("MaxGlassFrameUnderlay()"),
                    "\(place) floats over Dew's content with clear glass but lays no MaxGlassFrameUnderlay under it: its rows read through")
      XCTAssertTrue(text.contains("MaxGlassFrameUnderlay.canShow("),
                    "\(place) must be clear only where its underlay shows (MaxGlassFrameUnderlay.canShow), live glass otherwise")
    }
  }

  // MARK: The scan itself

  private func scan(_ text: String) -> [String] { TwinClearGlassScan.sites(in: text).map { "\($0.anchor): \($0.form)" } }

  func testALiteralTrueOnOneLineIsASite() {
    XCTAssertEqual(scan("final class A {\n  func f() { view.overDesktop = true }\n}\n"), ["A: overDesktop = true"])
  }

  func testAMarkWrittenOverSeveralLinesIsASite() {
    XCTAssertEqual(scan("final class A {\n  func f() {\n    view.overDesktop =\n      true\n  }\n}\n"), ["A: overDesktop = true"])
    XCTAssertEqual(scan("struct B {\n  let g = TwinPanelGlass(app: app,\n    maxGlassOverDesktop:\n      true)\n}\n"),
                   ["B: maxGlassOverDesktop: true"])
  }

  func testAConditionalOrVariableMarkIsASite() {
    XCTAssertEqual(scan("class A { func f() { view.overDesktop = onFrame ? true : false } }"),
                   ["A: overDesktop = onFrame ? true : false"])
    XCTAssertEqual(scan("class A { func f() { glass.maxGlassOverDesktop = flag } }"), ["A: maxGlassOverDesktop = flag"])
    XCTAssertEqual(scan("class A { func f() { glass.overFrostedUnderlay = frosted } }"), ["A: overFrostedUnderlay = frosted"])
    XCTAssertEqual(scan("class A { func f() { make(overDesktop: isOnFrame) } }"), ["A: overDesktop: isOnFrame"])
  }

  func testFalseDeclarationsComparisonsCommentsAndStringsAreNotSites() {
    let text = """
      final class A {
        var overDesktop = false { didSet {} }
        init(overDesktop: Bool = false) {}
        func f() {
          view.overDesktop = false
          make(overDesktop: false)
          if view.overDesktop == true {}
          // view.overDesktop = true
          /* view.overDesktop = true */
          log("view.overDesktop = true")
        }
      }
      """
    XCTAssertEqual(scan(text), [])
  }

  func testAClearKindMadeOutsideTheGlassIsASite() {
    XCTAssertEqual(scan("struct A { func f() { glass.force(TwinMaxGlassView.Kind.clear) } }"), ["A: kind .clear"])
    XCTAssertEqual(scan("struct A { func f() { kind = .clear } }"), ["A: kind .clear"])
    // An NSColor `.clear` returned elsewhere is not the glass's kind.
    XCTAssertEqual(scan("struct A { var c: NSColor { return .clear } }"), [])
  }

  func testTheAnchorIsTheEnclosingTypeAndASecondSiteCounts() {
    let text = """
      final class Outer {
        final class Inner {
          func f() { a.overDesktop = true; b.overDesktop = true }
        }
        func g() { c.overDesktop = true }
      }
      extension Outer.Inner { func h() { d.overDesktop = true } }
      """
    XCTAssertEqual(scan(text), ["Outer.Inner: overDesktop = true", "Outer.Inner: overDesktop = true",
                                "Outer: overDesktop = true", "Outer.Inner: overDesktop = true"])
  }
}

/// Finds the twin's clear-glass sites in Swift source (`MaxGlassClearGlassListTwinTests`).
enum TwinClearGlassScan {
  struct Site: Equatable {
    /// The enclosing types, outermost first, joined by "." ("(file)" at the top level).
    let anchor: String
    /// What sets it ("overDesktop = true", "maxGlassOverDesktop: flag", "kind .clear").
    let form: String
  }

  /// `text` with its comments and the insides of its string literals blanked to spaces (newlines kept), so every offset and
  /// line stays where it was.
  static func stripped(_ text: String) -> String {
    var u = Array(text.utf16)
    let n = u.count
    let slash: UInt16 = 47, star: UInt16 = 42, quote: UInt16 = 34, backslash: UInt16 = 92, newline: UInt16 = 10, space: UInt16 = 32
    func blank(_ from: Int, _ to: Int) { for k in from..<min(to, n) where u[k] != newline { u[k] = space } }
    var i = 0
    while i < n {
      if u[i] == slash, i + 1 < n, u[i + 1] == slash {
        var j = i
        while j < n, u[j] != newline { j += 1 }
        blank(i, j); i = j
      } else if u[i] == slash, i + 1 < n, u[i + 1] == star {
        var j = i + 2
        while j + 1 < n, !(u[j] == star && u[j + 1] == slash) { j += 1 }
        j = min(n, j + 2)
        blank(i, j); i = j
      } else if u[i] == quote, i + 2 < n, u[i + 1] == quote, u[i + 2] == quote {
        var j = i + 3
        while j + 2 < n, !(u[j] == quote && u[j + 1] == quote && u[j + 2] == quote) { j += 1 }
        j = min(n, j + 3)
        blank(i + 1, j - 1); i = j
      } else if u[i] == quote {
        var j = i + 1
        while j < n, u[j] != quote, u[j] != newline { j += u[j] == backslash ? 2 : 1 }
        j = min(n, j + 1)
        blank(i + 1, j - 1); i = j
      } else {
        i += 1
      }
    }
    return String(decoding: u, as: UTF16.self)
  }

  private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
  private static let declaration = regex(#"\b(class|struct|enum|extension|actor|protocol)\s+([A-Za-z_][A-Za-z0-9_.]*)"#)
  private static let notTypeNames: Set<String> = ["func", "var", "let", "override", "final", "private", "public", "internal",
                                                  "fileprivate", "static", "case", "open", "required", "convenience"]
  /// `x.overDesktop = …` / `overDesktop = …` (not `==`), over several lines too; `overFrostedUnderlay` too (clear on a
  /// picture the page has already frosted, today's `maxGlassOverFrostedUnderlay`).
  private static let assignment = regex(#"\b(overDesktop|maxGlassOverDesktop|overFrostedUnderlay)\s*=(?!=)\s*([^\n;{}]*)"#)
  /// `overDesktop: …` as an argument (a parameter's type, `: Bool`, isn't one).
  private static let label = regex(#"\b(overDesktop|maxGlassOverDesktop)\s*:\s*([^\n,)]*)"#)
  /// A `.clear` kind named outright.
  private static let kind = regex(#"\bKind\s*\.\s*clear\b|\bkind\s*=\s*\.clear\b"#)
  /// `return .clear` inside the glass itself (its choice of kind).
  private static let returned = regex(#"\breturn\s+\.clear\b"#)

  static func sites(in text: String) -> [Site] {
    let s = stripped(text)
    let ns = s as NSString
    let all = NSRange(location: 0, length: ns.length)
    // Each type's body (the offsets of its braces), nested types inside their own.
    var bodies: [(open: Int, close: Int, name: String)] = []
    for m in declaration.matches(in: s, range: all) {
      let name = ns.substring(with: m.range(at: 2))
      guard !notTypeNames.contains(name) else { continue }
      let open = ns.range(of: "{", options: [], range: NSRange(location: m.range.upperBound, length: ns.length - m.range.upperBound))
      guard open.location != NSNotFound else { continue }
      var depth = 0, k = open.location
      while k < ns.length {
        let c = ns.character(at: k)
        if c == 123 { depth += 1 } else if c == 125 { depth -= 1; if depth == 0 { break } }
        k += 1
      }
      bodies.append((open.location, k, name))
    }
    bodies.sort { $0.open < $1.open }
    func anchor(_ at: Int) -> String {
      let names = bodies.filter { $0.open < at && at < $0.close }.map(\.name)
      return names.isEmpty ? "(file)" : names.joined(separator: ".")
    }
    func value(_ m: NSTextCheckingResult) -> String {
      ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var found: [(Int, Site)] = []
    for m in assignment.matches(in: s, range: all) {
      let v = value(m)
      guard v != "false" else { continue }
      found.append((m.range.location, Site(anchor: anchor(m.range.location), form: "\(ns.substring(with: m.range(at: 1))) = \(v)")))
    }
    for m in label.matches(in: s, range: all) {
      let v = value(m)
      guard v != "false", !v.hasPrefix("Bool") else { continue }
      found.append((m.range.location, Site(anchor: anchor(m.range.location), form: "\(ns.substring(with: m.range(at: 1))): \(v)")))
    }
    for m in kind.matches(in: s, range: all) {
      found.append((m.range.location, Site(anchor: anchor(m.range.location), form: "kind .clear")))
    }
    for m in returned.matches(in: s, range: all) {
      let a = anchor(m.range.location)
      guard a.split(separator: ".").contains("TwinMaxGlassView") else { continue }
      found.append((m.range.location, Site(anchor: a, form: "kind .clear")))
    }
    return found.sorted { $0.0 < $1.0 }.map(\.1)
  }
}
