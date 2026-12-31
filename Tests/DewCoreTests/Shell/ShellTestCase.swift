import XCTest
@testable import DewCore

/// Base class for shell-state tests: a fresh `UserDefaults` suite per test, this process's own (`TestDefaults`: a plain
/// name is every test process's on the Mac, so another run's removal of it would show here), emptied in tearDown, and a
/// deterministic `ManualScheduler` (no real sleeping).
@MainActor
class ShellTestCase: XCTestCase {
  private var testSuiteName: String!
  var testDefaults: UserDefaults!
  var scheduler: ManualScheduler!

  override func setUp() async throws {
    try await super.setUp()
    testSuiteName = TestDefaults.name("Shell.")
    testDefaults = UserDefaults(suiteName: testSuiteName)!
    scheduler = ManualScheduler()
  }

  override func tearDown() async throws {
    TestDefaults.clear(testSuiteName)
    testDefaults = nil
    testSuiteName = nil
    scheduler = nil
    try await super.tearDown()
  }
}

/// Main-actor counter for closures handed to schedulers/toasts/undo.
@MainActor
final class ShellCallLog {
  private(set) var entries: [String] = []
  var count: Int { entries.count }

  func record(_ entry: String = "") {
    entries.append(entry)
  }
}

/// Records whether an Observation `onChange` fired.
final class ShellChangeFlag: @unchecked Sendable {
  var fired = false
}
