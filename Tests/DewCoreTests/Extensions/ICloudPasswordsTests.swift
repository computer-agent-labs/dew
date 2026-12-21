import XCTest
@testable import DewCore

/// When Dew offers its own Apple Passwords connect in place of the iCloud Passwords extension (`ICloudPasswords`).
final class ICloudPasswordsTests: XCTestCase {
  func testTheConnectCard() {
    let replaced = ICloudPasswords.key(.replaceExtension), elsewhere = ICloudPasswords.key(.removedElsewhere)
    typealias Row = (String, ICloudPasswords.ConnectAsk?, Bool, Bool, Bool, Bool, Bool, Set<String>)
    // label, want, offered, Dew Keychain fills, connected, installed, removed by another Mac, answered
    let rows: [Row] = [
      ("the extension in, not connected", .replaceExtension, true, true, false, true, false, []),
      ("the helper refuses Dew, or Dew can't read it: no Connect to offer", nil, false, true, false, true, false, []),
      ("another password manager is the default", nil, true, false, false, true, false, []),
      ("connected already: the Remove card's", nil, true, true, true, true, false, []),
      ("answered here", nil, true, true, false, true, false, [replaced]),
      ("another Mac's uninstall took it off", .removedElsewhere, true, true, false, false, true, []),
      ("kept here when asked, then another Mac's uninstall took it off: asked again", .removedElsewhere, true, true, false, false, true, [replaced]),
      ("another Mac's removal answered here", nil, true, true, false, false, true, [elsewhere]),
      ("in again after another Mac's removal: the card about it here", .replaceExtension, true, true, false, true, true, [elsewhere]),
      ("removed by hand here, never in", nil, true, true, false, false, false, []),
      ("another Mac's removal on a Mac that refuses Dew", nil, false, true, false, false, true, []),
      ("another Mac's removal while another manager is the default", nil, true, false, false, false, true, []),
      ("another Mac's removal, connected here", nil, true, true, true, false, true, []),
      ("the Remove card's answer doesn't count", .replaceExtension, true, true, false, true, false, [ICloudPasswords.removeKey]),
      ("connected once, then disconnected, the extension in: no card", nil, true, true, false, true, false,
       Set(ICloudPasswords.disconnectAnswers)),
      ("connected once, then disconnected, another Mac's removal: no card", nil, true, true, false, false, true,
       Set(ICloudPasswords.disconnectAnswers)),
    ]
    for (label, want, offered, fills, connected, installed, elsewhereRemoval, answered) in rows {
      XCTAssertEqual(ICloudPasswords.connectAsk(offered: offered, dewKeychainFills: fills, connected: connected, installed: installed,
                                                removedByAnotherMac: elsewhereRemoval, answered: answered), want, label)
    }
  }

  func testTheInstallCard() {
    typealias Row = (String, ICloudPasswords.InstallCard, ApplePasswordsHelperRoute, Bool, Bool)
    let rows: [Row] = [
      ("accepts, Dew Keychain fills, not connected", .connect, .accepts, true, false),
      ("accepts, connected", .connected, .accepts, true, true),
      ("accepts, another password manager is the default", .prompt, .accepts, false, false),
      ("refuses", .notWorkingYet, .refuses, true, false),
      ("can't read it", .notWorkingYet, .unknown, true, false),
      ("refuses, another password manager is the default: still its card", .notWorkingYet, .refuses, false, false),
    ]
    for (label, want, route, fills, connected) in rows {
      XCTAssertEqual(ICloudPasswords.installCard(route: route, dewKeychainFills: fills, connected: connected), want, label)
    }
  }
}
