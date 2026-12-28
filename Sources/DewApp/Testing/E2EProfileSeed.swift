#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import CryptoKit
import DewCore
import Foundation

/// What an E2E run's reset profile starts with, so it's the profile a last run would have left rather than one that has
/// never run: the extensions given with `--load-extension` (`run-e2e.sh` loads the probe extension) kept for the top bar
/// as a launch keeps them (`ExtensionsBarMemory`), none pinned. The bar then draws the puzzle from the first frame, as it
/// does for a person, instead of making room for it when the engine lists the extensions mid-test.
///
/// Only an E2E suite's launch on a profile `--reset-state` just emptied, with the real engine; `--e2e-no-profile-seed`
/// leaves the profile empty, for a spec that checks a first-ever launch. A launch's own saving and reading of the list is
/// `extensions-first-frame`'s (three launches, nothing seeded: the first one saves it).
enum E2EProfileSeed {
  static let offSwitch = "e2e-no-profile-seed"

  @MainActor static func seed(options: LaunchOptions) {
    guard options.e2eSuite != nil, options.resetState, !options.mockEngine,
          !options.passthroughSwitches.keys.contains(offSwitch), !options.unpackedExtensions.isEmpty else { return }
    let directory = options.dataDirectory
    guard !FileManager.default.fileExists(atPath: ExtensionsBarMemory.url(in: directory).path) else { return }
    let entries = options.unpackedExtensions.compactMap { entry($0.path) }
    guard !entries.isEmpty else { return }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    ExtensionsBarMemory(extensions: entries).save(in: directory)
  }

  /// The extension in `path` as Chromium lists an unpacked one: its id from its folder's path (the first 128 bits of its
  /// SHA-256, each hex digit as a letter a–p), and its name from its manifest.
  static func entry(_ path: String) -> ExtensionsBarMemory.Entry? {
    let folder = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
          let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return ExtensionsBarMemory.Entry(id: id(forPath: folder.path), name: manifest["name"] as? String ?? "",
                                     isEnabled: true, needsPermissionApproval: false)
  }

  static func id(forPath path: String) -> String {
    let letters = Array("abcdefghijklmnop")
    return SHA256.hash(data: Data(path.utf8)).prefix(16).map { "\(letters[Int($0 >> 4)])\(letters[Int($0 & 0xf)])" }.joined()
  }
}
