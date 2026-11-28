#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation
import DewCore

/// The store behind an import's extension installs, scripted per id (E2E: no real install, nothing fetched). Answers as
/// Chrome and the store do: an install with the person's copy goes through unless the
/// current version asks for more ("Manifest file is invalid"); its current manifest is "current:<id>", whose lines are
/// the ones scripted.
@MainActor
final class E2EScriptedWebStore: WebStoreInstalling {
  enum Outcome {
    case installs
    case notOnStore
    case unreachable
    case asksForMore([String])
  }

  var outcomes: [String: Outcome] = [:]
  /// Each install's time, so a test sees them come in one by one.
  var delay: Duration = .milliseconds(400)
  private(set) var installed: [String] = []
  private(set) var installedWith: [String: String] = [:]

  init(_ outcomes: [String: Outcome] = [:]) { self.outcomes = outcomes }

  func install(_ id: String, manifest: String, name: String) async -> (installed: Bool, result: String) {
    try? await Task.sleep(for: delay)
    switch outcomes[id] ?? .installs {
    case .installs:
      return done(id, manifest)
    case .asksForMore:
      return manifest == "current:\(id)" ? done(id, manifest) : (false, "error:Manifest file is invalid")
    case .notOnStore, .unreachable:
      return (false, "error:Download interrupted")
    }
  }

  func currentManifest(_ id: String) async -> WebStoreManifest.Lookup {
    switch outcomes[id] ?? .installs {
    case .installs, .asksForMore: return .manifest("current:\(id)")
    case .notOnStore: return .notOnStore
    case .unreachable: return .unreachable
    }
  }

  func permissionWarnings(forManifest manifest: String) async -> [String]? {
    guard manifest.hasPrefix("current:"), case .asksForMore(let lines) = outcomes[String(manifest.dropFirst(8))] ?? .installs else { return [] }
    return lines
  }

  private func done(_ id: String, _ manifest: String) -> (installed: Bool, result: String) {
    installed.append(id)
    installedWith[id] = manifest
    return (true, "ok")
  }
}
