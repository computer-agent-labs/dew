import Foundation

/// The checkout the unit tests read their fixtures and sources from, found when the tests run.
///
/// Never from `#filePath`: that would compile the checkout's path into the test bundle, so a build tree moved to
/// another folder couldn't reuse its compiled objects (and with Xcode's prefix mapping on, the path compiles to a
/// placeholder no file is at). In order:
/// 1. `DEW_TEST_CHECKOUT`, which `make test` and the test Macs set (`TEST_RUNNER_DEW_TEST_CHECKOUT=<checkout>` for
///    `xcodebuild test`: xcodebuild hands `TEST_RUNNER_` variables to the tests without the prefix). It must be a
///    checkout, or every test that reads a file fails on that.
/// 2. Up from the test bundle: the checkout whose build folder holds it (`-derivedDataPath build/DerivedData`).
/// 3. Up from the working folder.
/// 4. `DEW_TEST_SCHEME_CHECKOUT`, which the shared scheme's Test action sets to `$(SRCROOT)`: Xcode's test button with
///    DerivedData outside the checkout. Last, because a test run from a saved `.xctestrun` carries the path the bundle
///    was built at, which a moved tree has left; and only if it's a checkout.
/// Nothing found stops the run with what to set, rather than reading files from a wrong place.
enum TestCheckout {
  static let root: URL = {
    switch resolve() {
    case let .success(url): return url
    case let .failure(why): fatalError(why.message)
    }
  }()

  /// `path` from the checkout's root (`Tests/DewCoreTests/…`, `Sources/…`, `docs/…`).
  static func file(_ path: String) -> URL { root.appendingPathComponent(path) }

  /// The private half's root (`Private/`), present when the checkout has it.
  static var privateRoot: URL { root.appendingPathComponent("Private") }

  struct Missing: Error { let message: String }

  static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment,
                      bundle: URL = Bundle(for: BundleMarker.self).bundleURL,
                      workingFolder: String = FileManager.default.currentDirectoryPath) -> Result<URL, Missing> {
    if let set = environment["DEW_TEST_CHECKOUT"], !set.isEmpty {
      let url = URL(fileURLWithPath: (set as NSString).expandingTildeInPath).standardizedFileURL
      guard isCheckout(url) else {
        return .failure(Missing(message: "DEW_TEST_CHECKOUT is \(url.path), which isn't a Dew checkout (no project.yml "
                                         + "and Tests/DewCoreTests there): set it to the checkout these tests were built from"))
      }
      return .success(url)
    }
    for start in [bundle, URL(fileURLWithPath: workingFolder)] {
      if let found = checkout(above: start) { return .success(found) }
    }
    if let scheme = environment["DEW_TEST_SCHEME_CHECKOUT"], !scheme.isEmpty {
      let url = URL(fileURLWithPath: scheme).standardizedFileURL
      if isCheckout(url) { return .success(url) }
    }
    let scheme = environment["DEW_TEST_SCHEME_CHECKOUT"].map { ", nor is the scheme's (\($0))" } ?? ""
    return .failure(Missing(message: "The unit tests can't find their checkout: the test bundle (\(bundle.path)) isn't "
                                     + "in one, nor is the working folder (\(workingFolder))\(scheme). Run `make test`, "
                                     + "or set TEST_RUNNER_DEW_TEST_CHECKOUT=<checkout> for xcodebuild."))
  }

  static func isCheckout(_ url: URL) -> Bool {
    let fm = FileManager.default
    return fm.fileExists(atPath: url.appendingPathComponent("project.yml").path)
      && fm.fileExists(atPath: url.appendingPathComponent("Tests/DewCoreTests").path)
  }

  static func checkout(above start: URL) -> URL? {
    var url = start.standardizedFileURL
    while url.path != "/" {
      if isCheckout(url) { return url }
      url.deleteLastPathComponent()
    }
    return nil
  }

  final class BundleMarker {}
}
