#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// After every test the runner names the workspaces it made and left behind (it deletes none). A test's leftovers pile
/// up through a launch: setup plans may hold at most 12 workspaces (or as many as there are), so three setup tests
/// late in a launch failed on thirteen workspaces left by earlier Dew Agent tests. The line says which test to fix.
/// Only workspaces made during the test are named (a test's own titles, never the person's in a `--profile` clone).
@MainActor
enum E2ELeftoverWorkspaces {
  struct Snapshot {
    /// Weak: after an account switch in the test, the last data's library goes, and a new one may take its address.
    weak var library: BrowserLibrary?
    let ids: Set<UUID>
  }

  /// The workspaces, archived ones too, as a test starts.
  static func snapshot() -> Snapshot? {
    guard let library = E2EDew.app?.library else { return nil }
    return Snapshot(library: library, ids: Set(all(library).map(\.id)))
  }

  /// The line for the workspaces made since `before` and still there (none when nothing was left, or when another
  /// account's data opened meanwhile: that library is another one).
  static func report(after test: String, before: Snapshot?) -> [String] {
    guard let before, let library = E2EDew.app?.library, library === before.library else { return [] }
    let left = all(library).filter { !before.ids.contains($0.id) }
    guard !left.isEmpty else { return [] }
    let names = left.map { "“\($0.title ?? "Untitled")”" }.joined(separator: ", ")
    let line = "\(left.count == 1 ? "a workspace was" : "\(left.count) workspaces were") left behind after \(test): \(names)"
    e2eLog.notice("⚠︎ \(line, privacy: .public)")
    return [line]
  }

  private static func all(_ library: BrowserLibrary) -> [Workspace] { library.workspaces + library.archivedWorkspaces }
}
