import XCTest

/// Our glass is clear where it's marked `maxGlassOverDesktop` (`MaxGlassModifier`) in a window lying over the desktop
/// picture: only its fill is drawn, and whatever Dew draws under it reads through at 35 % (light) / 15 % (dark). That's
/// right only where nothing but the frame (or the desktop) can ever be under it. Over Dew's own rows or pages the
/// surface must lay the frame's own picture under itself first (`MaxGlassFrameUnderlay`; the open workspace row let the
/// page rows read through) and be clear only where that underlay can show (`MaxGlassFrameUnderlay.canShow`), live glass
/// otherwise.
///
/// Every site is listed: the file, the type it sits in (nested types joined by "."), and how many sites that type has, each
/// with its reason. A site is any setting of the mark that isn't a literal `false`: `.environment(\.maxGlassOverDesktop, …)`
/// with `true`, a variable or a condition, written over several lines or not; `….maxGlassOverDesktop = …`; or the mark
/// passed as an argument. A new site, even in a file already listed, is a choice made here (a per-file string match let multiline, conditional and second sites through). On screen: the
/// E2E `glass legibility:` table (`UIGlassLegibilityTests`).
final class MaxGlassClearGlassListTests: XCTestCase {
  struct Place: Hashable, CustomStringConvertible {
    let file: String
    let anchor: String
    var description: String { "\(file) › \(anchor)" }
  }

  /// Sites with only the frame (or the desktop) under their clear glass: how many, and why.
  static let clearOverTheFrame: [Place: (count: Int, why: String)] = [
    Place(file: "DewApp/Shell/RootView.swift", anchor: "RootView"): (1, "the frame itself, the window's bottom layer"),
    Place(file: "DewApp/Account/SignInCard.swift", anchor: "SignInCard"): (1, "the sign-in card is the window, right on the desktop"),
    Place(file: "DewApp/Onboarding/SetupPieces.swift", anchor: "SetupCard"): (1, "the setup card is the window, right on the desktop"),
    Place(file: "DewApp/Content/NewPage/NewPageBackgroundView.swift", anchor: "IncognitoNewPageView"):
      (1, "the incognito new page: the page card's own background, on the frame"),
    Place(file: "DewApp/Sidebar/Rows/Embossed.swift", anchor: "EmbossedCardBackground"):
      (1, "the sidebar's cards (update, crash note, now playing): laid in the column, they push the list up; in a mini-window "
        + "there's no picture, so live"),
    Place(file: "DewApp/Sidebar/WorkspaceRow/WorkspaceRowTitleView.swift", anchor: "WorkspaceTitleBubbleArtwork"):
      (1, "the workspace title's circle, round its own icon in the title row"),
    Place(file: "DewApp/Updates/UpdateReadyCard.swift", anchor: "EmbossedGlassCircle"): (1, "the update card's arrow, on the card"),
  ]

  /// Sites that float over Dew's content yet may be clear, because their surface lays the frame's own picture under itself
  /// (`MaxGlassFrameUnderlay()` in the file) and is clear only where it can show (`MaxGlassFrameUnderlay.canShow`).
  static let clearOverItsUnderlay: [Place: (count: Int, why: String)] = [
    Place(file: "DewApp/Sidebar/WorkspaceRow/WorkspaceRowView.swift", anchor: "WorkspaceRowRestBackground"):
      (1, "the open workspace row at rest, over the page rows (its drip's material is a fill over the same underlay)"),
  ]

  /// Sites whose glass lies on the new page's frosted picture (`maxGlassOverFrostedUnderlay`) and so draws its fill alone:
  /// how many, and why.
  static let clearOverTheFrostedPicture: [Place: (count: Int, why: String)] = [
    Place(file: "DewApp/Sidebar/Rows/Embossed.swift", anchor: "EmbossedCardBackground"):
      (1, "cards and chips on a frosted page (Agents' pages, a Dew Agent chat's tab): the picture under them is already blurred "
        + "28 pt under its veil, and the transcript is masked clear before it reaches the composer"),
  ]

  static var sources: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources")
  }

  func testEveryClearGlassSiteIsListedWithItsReason() throws {
    var found: [Place: Int] = [:]
    var texts: [String: String] = [:]
    let root = Self.sources.standardizedFileURL.path + "/"
    let files = FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    XCTAssertFalse(files.isEmpty, "the sources are readable from the test")
    for file in files where file.pathExtension == "swift" {
      let text = try String(contentsOf: file, encoding: .utf8)
      let name = file.standardizedFileURL.path.replacingOccurrences(of: root, with: "")
      if name.hasPrefix("DewTwin") { continue }   // the AppKit twin's sites have their own list (MaxGlassClearGlassListTwinTests)
      texts[name] = text
      for site in ClearGlassScan.sites(in: text) { found[Place(file: name, anchor: site.anchor), default: 0] += 1 }
    }
    let listed = Self.clearOverTheFrame.merging(Self.clearOverItsUnderlay) { a, _ in a }
    for (place, count) in found.sorted(by: { $0.key.description < $1.key.description }) {
      guard let entry = listed[place] else {
        XCTFail("\(place) makes our glass clear (\(count) site(s)): add it to clearOverTheFrame only if nothing but the frame "
                + "can ever be under it, else leave the glass live (glass on glass) or lay a MaxGlassFrameUnderlay under it and "
                + "add it to clearOverItsUnderlay, and add the surface to the E2E glass legibility table")
        continue
      }
      XCTAssertEqual(count, entry.count, "\(place): \(count) clear-glass sites, \(entry.count) listed (\(entry.why)); a new one "
                     + "is a choice made in this list")
    }
    for place in listed.keys.sorted(by: { $0.description < $1.description }) where found[place] == nil {
      XCTFail("\(place) no longer makes clear glass: take it out of the list")
    }
    for place in Self.clearOverItsUnderlay.keys.sorted(by: { $0.description < $1.description }) {
      let text = ClearGlassScan.stripped(texts[place.file] ?? "")
      XCTAssertTrue(text.contains("MaxGlassFrameUnderlay()"),
                    "\(place) floats over Dew's content with clear glass but lays no MaxGlassFrameUnderlay under it: its rows read through")
      XCTAssertTrue(text.contains("MaxGlassFrameUnderlay.canShow("),
                    "\(place) must be clear only where its underlay shows (MaxGlassFrameUnderlay.canShow), live glass otherwise")
    }
  }

  /// The frosted-underlay mark's sites (`maxGlassOverFrostedUnderlay`): each listed with its reason, as the desktop mark's.
  func testEveryFrostedUnderlaySiteIsListedWithItsReason() throws {
    var found: [Place: Int] = [:]
    let root = Self.sources.standardizedFileURL.path + "/"
    let files = FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    for file in files where file.pathExtension == "swift" {
      let name = file.standardizedFileURL.path.replacingOccurrences(of: root, with: "")
      if name.hasPrefix("DewTwin") { continue }
      let text = try String(contentsOf: file, encoding: .utf8)
      for site in ClearGlassScan.sites(in: text, mark: "maxGlassOverFrostedUnderlay") { found[Place(file: name, anchor: site.anchor), default: 0] += 1 }
    }
    for (place, count) in found.sorted(by: { $0.key.description < $1.key.description }) {
      guard let entry = Self.clearOverTheFrostedPicture[place] else {
        XCTFail("\(place) draws our glass without its backdrop over a frosted picture (\(count) site(s)): list it in "
                + "clearOverTheFrostedPicture only if what's under it is the frosted picture alone")
        continue
      }
      XCTAssertEqual(count, entry.count, "\(place): \(count) sites, \(entry.count) listed (\(entry.why))")
    }
    for place in Self.clearOverTheFrostedPicture.keys where found[place] == nil {
      XCTFail("\(place) no longer sets the frosted-underlay mark: take it out of the list")
    }
  }

  // MARK: The scan itself

  private func scan(_ text: String) -> [String] { ClearGlassScan.sites(in: text).map { "\($0.anchor): \($0.form)" } }

  func testALiteralTrueOnOneLineIsASite() {
    XCTAssertEqual(scan("struct A: View {\n  var body: some View { G().environment(\\.maxGlassOverDesktop, true) }\n}\n"),
                   ["A: environment true"])
  }

  func testAMarkWrittenOverSeveralLinesIsASite() {
    XCTAssertEqual(scan("struct A {\n  var body: some View {\n    G().environment(\n      \\.maxGlassOverDesktop,\n      true\n    )\n  }\n}\n"),
                   ["A: environment true"])
  }

  func testAConditionalOrVariableMarkIsASite() {
    XCTAssertEqual(scan("struct A { var body: some View { G().environment(\\.maxGlassOverDesktop, onFrame ? true : false) } }"),
                   ["A: environment onFrame ? true : false"])
    XCTAssertEqual(scan("struct A { var body: some View { G().environment(\\.maxGlassOverDesktop, flag) } }"),
                   ["A: environment flag"])
    XCTAssertEqual(scan("struct A { func f() { env.maxGlassOverDesktop = isOnFrame } }"), ["A: = isOnFrame"])
    XCTAssertEqual(scan("struct A { func f() { make(maxGlassOverDesktop: isOnFrame) } }"), ["A: : isOnFrame"])
  }

  func testFalseDeclarationsReadsCommentsAndStringsAreNotSites() {
    let text = """
      public extension EnvironmentValues {
        var maxGlassOverDesktop: Bool {
          get { self[OverDesktopKey.self] }
          set { self[OverDesktopKey.self] = newValue }
        }
      }
      struct A: View {
        @Environment(\\.maxGlassOverDesktop) private var overDesktop
        var body: some View {
          G().environment(\\.maxGlassOverDesktop, false)
          if env.maxGlassOverDesktop == true {}
          // G().environment(\\.maxGlassOverDesktop, true)
          /* G().environment(\\.maxGlassOverDesktop, true) */
          log(".environment(\\\\.maxGlassOverDesktop, true)")
        }
      }
      """
    XCTAssertEqual(scan(text), [])
  }

  func testTheAnchorIsTheEnclosingTypeAndASecondSiteCounts() {
    let text = """
      struct Outer {
        struct Inner {
          var body: some View { G().environment(\\.maxGlassOverDesktop, true).environment(\\.maxGlassOverDesktop, a) }
        }
        var body: some View { G().environment(\\.maxGlassOverDesktop, true) }
      }
      extension Outer.Inner { func h() -> some View { G().environment(\\.maxGlassOverDesktop, true) } }
      """
    XCTAssertEqual(scan(text), ["Outer.Inner: environment true", "Outer.Inner: environment a",
                                "Outer: environment true", "Outer.Inner: environment true"])
  }
}

/// Finds today's clear-glass sites in Swift source (`MaxGlassClearGlassListTests`). The twin's has the same shape
/// (`TwinClearGlassScan`) for its `overDesktop` marks.
enum ClearGlassScan {
  struct Site: Equatable {
    /// The enclosing types, outermost first, joined by "." ("(file)" at the top level).
    let anchor: String
    /// What sets it ("environment true", "= flag", ": flag").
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
  /// The mark's three forms, for `mark` (`maxGlassOverDesktop`, or `maxGlassOverFrostedUnderlay`):
  /// `.environment(\.<mark>, …)` over several lines too; `….<mark> = …` (not `==`); `<mark>: …` as an argument (a
  /// property's type, `: Bool`, isn't one).
  private static func patterns(_ mark: String) -> (environment: NSRegularExpression, assignment: NSRegularExpression,
                                                   label: NSRegularExpression) {
    (regex(#"\.environment\(\s*\\\."# + mark + #"\s*,\s*([^)]*?)\s*\)"#),
     regex(#"\b"# + mark + #"\s*=(?!=)\s*([^\n;{}]*)"#),
     regex(#"\b"# + mark + #"\s*:\s*([^\n,)]*)"#))
  }

  static func sites(in text: String, mark: String = "maxGlassOverDesktop") -> [Site] {
    let (environment, assignment, label) = patterns(mark)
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
      ns.substring(with: m.range(at: 1)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    var found: [(Int, Site)] = []
    for m in environment.matches(in: s, range: all) {
      let v = value(m)
      guard v != "false" else { continue }
      found.append((m.range.location, Site(anchor: anchor(m.range.location), form: "environment \(v)")))
    }
    for m in assignment.matches(in: s, range: all) {
      let v = value(m)
      guard v != "false" else { continue }
      found.append((m.range.location, Site(anchor: anchor(m.range.location), form: "= \(v)")))
    }
    for m in label.matches(in: s, range: all) {
      let v = value(m)
      guard v != "false", !v.hasPrefix("Bool") else { continue }
      found.append((m.range.location, Site(anchor: anchor(m.range.location), form: ": \(v)")))
    }
    return found.sorted { $0.0 < $1.0 }.map(\.1)
  }
}
