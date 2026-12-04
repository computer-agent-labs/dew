import XCTest
@testable import DewCore

/// Chromium's code-sign clone (`CodeSignClone`) is off only for a Dew run from Downloads, Desktop or Documents, where it
/// would make macOS ask for that folder; the launch's own `disable-features` stay.
final class CodeSignCloneTests: XCTestCase {
  private let home = "/Users/someone"

  func testOffOnlyInsideTheGuardedFolders() {
    let rows: [(String, String, Bool)] = [
      ("Downloads", "/Users/someone/Downloads/Dew.app", true),
      ("Desktop", "/Users/someone/Desktop/Dew.app", true),
      ("Documents, deeper", "/Users/someone/Documents/Apps/Dew.app", true),
      ("other case", "/Users/someone/downloads/Dew.app", true),
      ("dots", "/Users/someone/Applications/../Downloads/./Dew.app", true),
      ("Applications", "/Applications/Dew.app", false),
      ("home Applications", "/Users/someone/Applications/Dew.app", false),
      ("translocated", "/private/var/folders/x3/abc/T/AppTranslocation/0A1B-2C3D/d/Dew.app", false),
      ("looks similar", "/Users/someone/Downloads2/Dew.app", false),
      ("another home", "/Users/other/Downloads/Dew.app", false),
      ("disk image", "/Volumes/Dew/Dew.app", false),
    ]
    for (label, path, off) in rows {
      let switches = CodeSignClone.applying(bundlePath: path, home: home, to: [:])
      XCTAssertEqual(switches["disable-features"] != nil, off, label)
      if off { XCTAssertEqual(switches["disable-features"], .some("MacAppCodeSignClone"), label) }
    }
  }

  func testKeepsTheLaunchsOwnSwitches() {
    let passed: [String: String?] = ["disable-features": "AsyncDns,NativeNotifications", "mute-audio": nil]
    let applied = CodeSignClone.applying(bundlePath: "/Users/someone/Downloads/Dew.app", home: home + "/", to: passed)
    XCTAssertEqual(applied["disable-features"], .some("AsyncDns,NativeNotifications,MacAppCodeSignClone"))
    XCTAssertEqual(applied["mute-audio"], .some(nil))
    XCTAssertEqual(CodeSignClone.applying(bundlePath: "/Applications/Dew.app", home: home, to: passed), passed)
  }
}
