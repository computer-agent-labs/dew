import XCTest

/// The AppKit twin's list of clear-glass marks (`MaxGlassClearGlassListTests` for today's app).
/// The twin's glass (`TwinMaxGlassView`, Sources/DewTwin/Support/TwinGlass.swift) is kind `.clear` where it's marked
/// `overDesktop = true` (or `maxGlassOverDesktop = true` on a `TwinPanelGlass`) in a window lying over the desktop
/// picture: only its fill is drawn, and whatever Dew draws under it reads through at 35 % (light) / 15 % (dark). That's
/// right only where nothing but the frame (or the desktop) can ever be under it; over Dew's own rows or pages the
/// surface must lay the frame's own picture under itself first (`MaxGlassFrameUnderlay`; the open workspace row). Every
/// mark in the twin's sources is listed here with its reason, so a new one is a choice made here. On screen the E2E
/// `glass legibility:` table runs in the twin too (`UIGlassLegibilityTests`).
final class MaxGlassClearGlassListTwinTests: XCTestCase {
  /// File (from `Sources/`) → why only the frame (or the desktop) is under its clear glass.
  static let clearOverTheFrame: [String: String] = [
    "DewTwin/Shell/TwinFrameBackground.swift": "the frame itself and its focus glass, the window's bottom layer (today's RootView)",
    "DewTwin/Shell/TwinContentPages.swift": "the incognito new page: the page card's own background, on the frame",
    "DewTwin/Group456/TwinSetupPieces.swift": "the setup card is the window, right on the desktop (the shell is hidden under it)",
    "DewTwin/Group456/TwinSignInIntro.swift": "the sign-in card is the window, right on the desktop; its dark frost comes in over"
      + " the intro's ripple sheet only during the intro, which stays as it is",
    "DewTwin/Sidebar/TwinUpdateReadyCard.swift": "the sidebar's embossed cards (update, its restart circle, crash note): laid in"
      + " the column, they push the list up; in a mini-window there's no picture, so live",
    "DewTwin/Sidebar/TwinNowPlayingCard.swift": "the player card, laid in the column under the list",
    "DewTwin/Group2/TwinWorkspaceRowTitle.swift": "the workspace title's circle, round its own icon in the title row",
  ]

  /// File → the surface that floats over Dew's content yet is clear, because it lays the frame's own picture under itself
  /// first (`MaxGlassFrameUnderlay`: one sheet with the frame, nothing under it read through).
  static let clearOverItsUnderlay: [String: String] = [
    "DewTwin/Group2/TwinWorkspaceRowView.swift": "the open workspace row (RestBackground at rest, the drip's material moving), over the page rows",
  ]

  static var sources: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources")
  }

  /// A clear-glass mark in the twin: `overDesktop = true` (`TwinMaxGlassView`) or `maxGlassOverDesktop = true`
  /// (`TwinPanelGlass`), with a literal `true` (the panel's forwarding of its own flag isn't a mark).
  static let mark = try! NSRegularExpression(pattern: #"\.(overDesktop|maxGlassOverDesktop)\s*=\s*true\b"#)

  func testEveryTwinClearGlassIsOneWithOnlyTheFrameUnderIt() throws {
    var marked = Set<String>(), underlaid = Set<String>()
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
      for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        let s = String(line)
        if Self.mark.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil { marked.insert(name) }
        if s.contains("MaxGlassFrameUnderlay()") { underlaid.insert(name) }
      }
    }
    let listed = Set(Self.clearOverTheFrame.keys).union(Self.clearOverItsUnderlay.keys)
    for file in marked.subtracting(listed).sorted() {
      XCTFail("\(file) makes the twin's glass clear (overDesktop): add it to clearOverTheFrame only if nothing but the frame "
              + "can ever be under it, else leave the glass live (glass on glass) or lay a MaxGlassFrameUnderlay under it "
              + "(clearOverItsUnderlay), and add the surface to the E2E glass legibility table")
    }
    for file in listed.subtracting(marked).sorted() {
      XCTFail("\(file) no longer marks clear glass: take it out of the twin's list")
    }
    for file in Self.clearOverItsUnderlay.keys.sorted() where !underlaid.contains(file) {
      XCTFail("\(file) floats over Dew's content with clear glass but lays no MaxGlassFrameUnderlay under it: its rows read through")
    }
  }
}
