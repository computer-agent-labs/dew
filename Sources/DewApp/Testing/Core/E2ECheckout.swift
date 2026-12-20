#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation

/// The checkout the harness reads its fixtures from (extensions, pages, scripts), found when the app runs.
///
/// Never from `#filePath`: that would compile the checkout's path into the app, so a build tree moved to another folder
/// couldn't reuse its compiled objects (and with Xcode's prefix mapping on, the path compiles to a placeholder no file
/// is at). Where it may be, in order:
/// 1. `DEW_E2E_CHECKOUT`, which run-e2e.sh sets to the checkout it runs in;
/// 2. the checkout whose build folder holds the app (`build/DerivedData/Build/Products/…/Dew.app`);
/// 3. a `repo` folder beside the app, then the app's own folder (a run on another Mac can keep the app beside an
///    uploaded checkout).
/// A file is taken from the first of these that has it; none having it is an error that names where it looked.
enum E2ECheckout {
  static func candidates(environment: [String: String] = ProcessInfo.processInfo.environment,
                         app: URL = Bundle.main.bundleURL) -> [URL] {
    var roots: [URL] = []
    if let set = environment["DEW_E2E_CHECKOUT"], !set.isEmpty {
      roots.append(URL(fileURLWithPath: (set as NSString).expandingTildeInPath))
    }
    var up = app.standardizedFileURL.deletingLastPathComponent()
    while up.path != "/" {
      if FileManager.default.fileExists(atPath: up.appendingPathComponent("project.yml").path)
        && FileManager.default.fileExists(atPath: up.appendingPathComponent("Tests/Fixtures").path) {
        roots.append(up)
        break
      }
      up.deleteLastPathComponent()
    }
    let beside = app.deletingLastPathComponent()
    roots += [beside.appendingPathComponent("repo"), beside]
    return roots
  }

  /// `path` (from a checkout's root) in the first candidate that has it.
  static func file(_ path: String, candidates: [URL] = candidates()) -> URL? {
    candidates.map { $0.appendingPathComponent(path) }.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// Why `path` wasn't found, and what to set.
  static func missing(_ path: String, candidates: [URL] = candidates()) -> String {
    "\(path) is in no checkout: looked in \(candidates.map(\.path).joined(separator: ", ")). run-e2e.sh sets "
      + "DEW_E2E_CHECKOUT to its checkout; a launch by hand needs it (or --fixtures-dir for the engine harness)"
  }
}
