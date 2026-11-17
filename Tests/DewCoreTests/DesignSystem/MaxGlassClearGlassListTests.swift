import XCTest

/// Our glass is clear where it's marked `maxGlassOverDesktop` (`MaxGlassModifier`): the desktop picture under the
/// window is its glass. That's right only where nothing but the frame can ever be under it; over Dew's own rows or
/// pages it lets their text read through, where Apple's nested glass blurs it (the open workspace row). Every mark in
/// the sources is in this list with the reason nothing else can lie under it, so a new one is a choice, made here.
/// Glass that can lie over content is checked on screen by the E2E `glass legibility:` table
/// (`UIGlassLegibilityTests`).
final class MaxGlassClearGlassListTests: XCTestCase {
  /// File (from `Sources/`) → why only the frame (or the desktop) is under its clear glass.
  static let clearOverTheFrame: [String: String] = [
    "DewApp/Shell/RootView.swift": "the frame itself, the window's bottom layer",
    "DewApp/Account/SignInCard.swift": "the sign-in card is the window, right on the desktop",
    "DewApp/Onboarding/SetupPieces.swift": "the setup card is the window, right on the desktop",
    "DewApp/Content/NewPage/NewPageBackgroundView.swift": "the incognito new page: the page card's own background, on the frame",
    "DewApp/Sidebar/Rows/Embossed.swift": "the sidebar's cards (update, crash note, now playing): laid in the column, they push the list up",
    "DewApp/Sidebar/WorkspaceRow/WorkspaceRowTitleView.swift": "the workspace title's circle, round its own icon in the title row",
    "DewApp/Updates/UpdateReadyCard.swift": "the update card's arrow, on the card",
  ]

  /// File → the surface that floats over Dew's content yet is clear, because it lays the frame's own picture under itself
  /// first (`MaxGlassFrameUnderlay`: one sheet with the frame, nothing under it read through).
  static let clearOverItsUnderlay: [String: String] = [
    "DewApp/Sidebar/WorkspaceRow/WorkspaceRowView.swift": "the open workspace row, over the page rows",
  ]

  static var sources: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources")
  }

  func testEveryClearGlassIsOneWithOnlyTheFrameUnderIt() throws {
    var marked = Set<String>(), underlaid = Set<String>()
    let root = Self.sources.standardizedFileURL.path + "/"
    let files = FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    XCTAssertFalse(files.isEmpty, "the sources are readable from the test")
    for file in files where file.pathExtension == "swift" {
      let text = try String(contentsOf: file, encoding: .utf8)
      for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        let name = file.standardizedFileURL.path.replacingOccurrences(of: root, with: "")
        if line.contains(#".environment(\.maxGlassOverDesktop, true)"#) { marked.insert(name) }
        if line.contains("MaxGlassFrameUnderlay()") { underlaid.insert(name) }
      }
    }
    let listed = Set(Self.clearOverTheFrame.keys).union(Self.clearOverItsUnderlay.keys)
    for file in marked.subtracting(listed).sorted() {
      XCTFail("\(file) makes our glass clear (maxGlassOverDesktop): add it to clearOverTheFrame only if nothing but the frame "
              + "can ever be under it, else leave the glass live (glass on glass) and add the surface to the E2E glass legibility table")
    }
    for file in listed.subtracting(marked).sorted() {
      XCTFail("\(file) no longer marks clear glass: take it out of the list")
    }
    for file in Self.clearOverItsUnderlay.keys.sorted() where !underlaid.contains(file) {
      XCTFail("\(file) floats over Dew's content with clear glass but lays no MaxGlassFrameUnderlay under it: its rows read through")
    }
  }
}
