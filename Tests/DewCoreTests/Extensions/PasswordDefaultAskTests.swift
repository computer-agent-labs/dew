import XCTest
@testable import DewCore

/// When Dew asks to make an extension that turned the browser's password saving off the default password manager.
final class PasswordDefaultAskTests: XCTestCase {
  private let bitwarden = "nngceckbapebfimnlniiiahkandclblb"
  private let onePassword = "aeblfdkhhhdcdjpifhhbdiojplfjncoa"
  /// A password manager Dew's list doesn't name (NordPass).
  private let unknown = "fooolghllnmhmmndgjiamiiodkpenpbb"
  private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

  private func decide(controllers: Set<String>, default current: String = ExtensionDefaults.builtIn, asked: Set<String> = [],
                      installed: Set<String>? = nil, installAsked: [String: Date] = [:]) -> PasswordDefaultAsk.Decision {
    PasswordDefaultAsk.decide(controllers: controllers, defaultPasswordManager: current, asked: asked, installed: installed ?? controllers,
                              installAsked: installAsked, now: now)
  }

  /// Any extension holding saving off, whether or not Dew's list names it.
  func testAsksAboutAnExtensionHoldingSavingOffWhileDewKeychainIsTheDefault() {
    XCTAssertEqual(decide(controllers: [bitwarden]), .init(ask: bitwarden))
    XCTAssertEqual(decide(controllers: [unknown]), .init(ask: unknown))
  }

  func testNoAsk() {
    let rows: [(String, PasswordDefaultAsk.Decision)] = [
      ("nothing holds it", decide(controllers: [])),
      ("another default", decide(controllers: [bitwarden], default: onePassword)),
      ("no password manager", decide(controllers: [bitwarden], default: ExtensionDefaults.off)),
      ("asked before", decide(controllers: [bitwarden], asked: [bitwarden])),
      ("not listed (uninstalled, list not read yet)", decide(controllers: [bitwarden], installed: [])),
    ]
    for (label, decision) in rows { XCTAssertEqual(decision, .init(), label) }
  }

  /// One that turns saving off as it comes in was asked by its install's question; one turned down there that does it
  /// later (its own setting) is asked once more.
  func testInstallQuestionCoversOnlyItsOwnInstall() {
    XCTAssertEqual(decide(controllers: [bitwarden], installAsked: [bitwarden: now.addingTimeInterval(-5)]),
                   .init(remember: [bitwarden]))
    XCTAssertEqual(decide(controllers: [bitwarden], installAsked: [bitwarden: now.addingTimeInterval(-PasswordDefaultAsk.installWindow - 1)]),
                   .init(ask: bitwarden))
  }

  /// The default holding saving off counts as asked: Dew Keychain again later, by any route (Settings, setup, another
  /// Mac's pick through sync), isn't a reason to ask about it.
  func testTheDefaultHoldingSavingOffIsRememberedAsAsked() {
    XCTAssertEqual(decide(controllers: [bitwarden], default: bitwarden), .init(remember: [bitwarden]))
    XCTAssertEqual(decide(controllers: [bitwarden], default: bitwarden, asked: [bitwarden]), .init())
    XCTAssertEqual(decide(controllers: [unknown], default: bitwarden), .init(), "another extension isn't answered by it")
  }

  func testOneAtATimeTheOthersNext() {
    XCTAssertEqual(decide(controllers: [onePassword, bitwarden]).ask, onePassword)
    XCTAssertEqual(decide(controllers: [onePassword, bitwarden], asked: [onePassword]).ask, bitwarden)
  }

  func testAskedSetSurvivesASaveAndOlderFilesReadEmpty() throws {
    var settings = ExtensionSettings()
    settings.passwordDefaultAsked = [bitwarden]
    let decoded = try JSONDecoder().decode(ExtensionSettings.self, from: JSONEncoder().encode(settings))
    XCTAssertEqual(decoded.passwordDefaultAsked, [bitwarden])
    XCTAssertEqual(try JSONDecoder().decode(ExtensionSettings.self, from: Data("{}".utf8)).passwordDefaultAsked, [])
  }
}
