import Foundation
import DewCore

/// `E2ECommandDriving` for the E2E runner (registered by `CommandSystem.install` only under `--e2e`).
@MainActor
final class E2ECommandDriver: E2ECommandDriving {
  private weak var system: CommandSystem?
  /// Keeps the driver alive (E2EDrivers holds it weakly).
  private static var current: E2ECommandDriver?
  /// The command system under test (command-track suites reach the extensions / import / passwords systems through it).
  static var system: CommandSystem? { current?.system }

  init(system: CommandSystem) { self.system = system }

  static func register(_ system: CommandSystem) {
    let driver = E2ECommandDriver(system: system)
    current = driver
    E2EDrivers.commands = driver
  }

  var e2eIsCommandBarOpen: Bool { system?.env.modals.modal?.isLazySearch == true }

  var e2eCommandBarText: String { system?.currentLazySearchModel?.searchText ?? "" }

  var e2eCommandBarResultsVersion: Int { system?.currentLazySearchModel?.computeCount ?? 0 }

  func e2eCommandBarResults() -> [E2ECommandBarRow] {
    guard let model = system?.currentLazySearchModel else { return [] }
    return model.flatOptions.map { option in
      E2ECommandBarRow(id: option.id, title: option.title, subtitle: option.subtitle, kind: option.action.name)
    }
  }

  var e2eIsInsertMode: Bool { system?.env.keyboard.inInsertMode ?? false }

  /// Case name of the command system's modal ("lazySearch", "workspaceMoveView", "sensitiveOperation", …).
  var e2ePresentedModalID: String? {
    guard let modal = system?.env.modals.modal else { return nil }
    let description = String(describing: modal)
    return String(description.prefix { $0 != "(" })
  }

  var e2eLastExecutedCommandID: String? { system?.env.lastExecutedCommandID?.rawValue }

  func e2eSeedHistory(count: Int) async {
    guard let env = system?.env else { return }
    let words = ["swift", "concurrency", "github", "pull", "request", "design", "system", "notion", "roadmap", "figma", "linear", "issue",
                 "invoice", "stripe", "docs", "api", "reference", "guide", "release", "notes", "browser", "chromium", "keyboard", "shortcut"]
    let hosts = ["github.com", "docs.google.com", "notion.so", "linear.app", "figma.com", "developer.apple.com", "stackoverflow.com",
                 "news.ycombinator.com", "youtube.com", "medium.com"]
    let now = Date()
    let entries = (0..<count).map { i in
      let title = (0..<4).map { words[(i &* 7 &+ $0 &* 13) % words.count] }.joined(separator: " ") + " \(i)"
      return HistoryEntry(url: URL(string: "https://\(hosts[i % hosts.count])/e2e/\(i)")!, lastVisitTitle: title,
                          visitScore: Double((i &* 7919) % 5000 + 100), lastVisit: now.addingTimeInterval(-Double(i) * 60))
    }
    // Pre-sorted (stable, by score) like the app's history index, so snapshots merge instead of sorting; the merged
    // order equals a stable sort of `app history + entries`.
    env.syntheticHistory = entries.enumerated().sorted { a, b in
      a.element.visitScore != b.element.visitScore ? a.element.visitScore > b.element.visitScore : a.offset < b.offset
    }.map(\.element)
    // Like the app some time after launch: history indexed, command bar views warmed.
    await LazySearchSnapshot.prewarm(env)
    system?.warmUpLazySearchViews()
  }
}

extension CommandSystem {
  func registerE2EDriverIfNeeded() {
    guard ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--e2e") }) else { return }
    E2ECommandDriver.register(self)
  }
}
