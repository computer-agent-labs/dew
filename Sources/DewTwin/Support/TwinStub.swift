import Foundation
import os

/// A surface the twin hasn't built yet (a same-named stub that says so, counted in the completeness meter,
/// never on a measured or proven route). Each call logs once per surface; `TwinStub.hits` lists the ones reached.
@MainActor
enum TwinStub {
  private static let log = Logger(subsystem: "com.dewbrowser.macos.twin", category: "not-built")
  private(set) static var hits: Set<String> = []

  static func notBuilt(_ surface: String) {
    guard hits.insert(surface).inserted else { return }
    log.notice("not built in the twin: \(surface, privacy: .public)")
  }
}
