import XCTest
@testable import DewCore

/// A Mac app keeps passkeys for macOS's sheet only when one of its extensions is a credential provider that says it
/// provides passkeys: the passkey card names the password manager only then.
final class PasskeyProviderAppTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("PasskeyProviderAppTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

  /// A folder shaped like an app, with one extension at `path` inside it (nothing to run: only folders and plists).
  private func app(_ name: String, extensionAt path: String?, point: String = PasskeyProviderApp.extensionPoint,
                   passkeys: Bool = true) throws -> URL {
    let app = root.appendingPathComponent("\(name).app")
    try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    guard let path else { return app }
    let info = app.appendingPathComponent(path).appendingPathComponent("Contents/Info.plist")
    try FileManager.default.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
    let plist: [String: Any] = ["NSExtension": [
      "NSExtensionPointIdentifier": point,
      "NSExtensionAttributes": ["ASCredentialProviderExtensionCapabilities": ["ProvidesPasskeys": passkeys]],
    ]]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: info)
    return app
  }

  func testOnlyACredentialProviderThatProvidesPasskeysCounts() throws {
    let cases: [(String, URL, Bool)] = [
      ("its own PlugIns", try app("Own", extensionAt: "Contents/PlugIns/AutoFill.appex"), true),
      ("a login item's", try app("Nested", extensionAt: "Contents/Library/LoginItems/Helper.app/Contents/PlugIns/AutoFill.appex"), true),
      ("passwords only", try app("PasswordsOnly", extensionAt: "Contents/PlugIns/AutoFill.appex", passkeys: false), false),
      ("another kind of extension", try app("Share", extensionAt: "Contents/PlugIns/Share.appex", point: "com.apple.share-services"), false),
      ("no extensions", try app("Plain", extensionAt: nil), false),
    ]
    for (label, url, expected) in cases {
      XCTAssertEqual(PasskeyProviderApp.providesPasskeys(at: url), expected, label)
    }
  }
}
