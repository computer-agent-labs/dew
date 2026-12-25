import XCTest
@testable import DewCore

/// When Dew shows the "connect its Mac app" card for the default password manager (Enpass: its app must allow Dew;
/// 1Password: Dew must be added in its app's settings).
final class PasswordAppCardTests: XCTestCase {
  private let enpass = "kmcfomidfpdkfieipokbalgegidffkal"
  private let onePassword = "aeblfdkhhhdcdjpifhhbdiojplfjncoa"

  func testStages() {
    typealias Row = (String, PasswordAppCard.Stage?, String, Bool, Bool, Set<String>)
    let rows: [Row] = [
      ("Enpass, its app here", .connect, enpass, true, true, []),
      ("Enpass, no app", .getApp, enpass, true, false, []),
      ("Enpass's extension still installing, or turned off", nil, enpass, false, true, []),
      ("Connect ended here", nil, enpass, true, true, [PasswordAppCard.key(enpass, .connect)]),
      ("Connect ended: no Get either", nil, enpass, true, false, [PasswordAppCard.key(enpass, .connect)]),
      ("Get ended here", nil, enpass, true, false, [PasswordAppCard.key(enpass, .getApp)]),
      ("Get ended, then the app came: Connect", .connect, enpass, true, true, [PasswordAppCard.key(enpass, .getApp)]),
      ("another manager ended doesn't count", .connect, enpass, true, true, [PasswordAppCard.key(onePassword, .connect)]),
      ("1Password, its app here", .connect, onePassword, true, true, []),
      ("1Password works without its app: nothing to get", nil, onePassword, true, false, []),
      ("1Password's extension turned off", nil, onePassword, false, true, []),
      ("1Password's Connect ended here", nil, onePassword, true, true, [PasswordAppCard.key(onePassword, .connect)]),
      ("Bitwarden needs no card", nil, "nngceckbapebfimnlniiiahkandclblb", true, true, []),
      ("Dew Keychain", nil, ExtensionDefaults.builtIn, true, true, []),
      ("no password manager", nil, ExtensionDefaults.off, true, true, []),
    ]
    for (label, want, current, installed, app, dismissed) in rows {
      XCTAssertEqual(PasswordAppCard.decide(current: current, extensionInstalled: installed, appFound: app, dismissed: dismissed), want, label)
    }
  }

  /// 1Password 7 has no place to add a browser: its app still says "On this Mac", but the card never opens it.
  func testConnectOpensOnlyAnAppThatTakesDew() throws {
    let known = try XCTUnwrap(ExtensionDefaults.passwordManagers.first { $0.id == onePassword })
    XCTAssertEqual(known.connectAppBundleIDs, ["com.1password.1password"])
    XCTAssertTrue(known.appBundleIDs.contains("com.agilebits.onepassword7"))
    let other = try XCTUnwrap(ExtensionDefaults.passwordManagers.first { $0.id == enpass })
    XCTAssertEqual(other.connectAppBundleIDs, other.appBundleIDs, "Enpass: any of its builds")
  }

  /// Enpass is offered only on a Mac with its app; the others always. A pick or an installed extension stays listed.
  func testEnpassListedOnlyWithItsApp() {
    typealias Row = (String, Bool, Bool, Bool)
    let rows: [Row] = [
      ("no app, not picked: hidden", false, false, false),
      ("its app here", true, false, true),
      ("kept: the default, a pick installing, or its extension in", true, true, false),
    ]
    for (label, listed, kept, app) in rows {
      let ids = ExtensionDefaults.listedPasswordManagers(kept: { $0 == self.enpass && kept },
                                                         appFound: { $0.id == self.enpass && app }).map(\.id)
      XCTAssertEqual(ids.contains(enpass), listed, label)
      XCTAssertTrue(ids.contains(onePassword), "\(label): 1Password always, app or not")
    }
  }

  func testManagersOnThisMacComeFirst() {
    let names = ExtensionDefaults.listedPasswordManagers(kept: { _ in false }, appFound: { ["Bitwarden", "Enpass"].contains($0.name) }).map(\.name)
    XCTAssertEqual(names, ["Bitwarden", "Enpass", "1Password", "Dashlane", "LastPass", "Keeper", "Proton Pass"],
                   "the ones on this Mac first, then the rest, each in list order")
  }

  /// The hidden list's managers are offered once kept (installed, the default or a pick), whatever the default is, after
  /// the pickers' own; one not installed isn't.
  func testHiddenListManagerListedOnceInstalledWhateverTheDefault() {
    let bitwarden = "nngceckbapebfimnlniiiahkandclblb"
    let nordPass = "eiaeiblijfjekdanodkjadfinkhbfgcd"
    let hidden = Set(ExtensionDefaults.hiddenPasswordManagers.map(\.id))
    func listed(_ kept: Set<String>) -> [String] {
      ExtensionDefaults.listedPasswordManagers(kept: { kept.contains($0) }, appFound: { $0.id == bitwarden }).map(\.id)
    }
    let ids = listed([bitwarden, nordPass])  // Bitwarden the default, NordPass installed
    XCTAssertEqual(ids.filter(hidden.contains), [nordPass], "the installed one, and no other of the hidden list")
    XCTAssertEqual(ids.first, bitwarden, "the one on this Mac still first")
    XCTAssertEqual(ids.last, nordPass, "after the pickers' own")
    XCTAssertTrue(hidden.isDisjoint(with: listed([bitwarden])), "none while none is installed")
  }

  func testDismissedSurvivesASaveAndOlderFilesReadEmpty() throws {
    var settings = ExtensionSettings()
    settings.passwordAppCardDismissed = [PasswordAppCard.key(enpass, .connect)]
    let decoded = try JSONDecoder().decode(ExtensionSettings.self, from: JSONEncoder().encode(settings))
    XCTAssertEqual(decoded.passwordAppCardDismissed, [PasswordAppCard.key(enpass, .connect)])
    XCTAssertEqual(try JSONDecoder().decode(ExtensionSettings.self, from: Data("{}".utf8)).passwordAppCardDismissed, [])
  }
}
