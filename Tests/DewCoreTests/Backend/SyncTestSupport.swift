import Foundation
@testable import DewCore

@MainActor
enum SyncFixtures {
  static let accountID = UUID(uuidString: "0E984725-C51C-4BF4-9960-E1C80E27ABA1")!

  static func defaults() -> UserDefaults {
    let name = TestDefaults.name("SyncTests.")
    let defaults = UserDefaults(suiteName: name)!
    TestDefaults.clear(name)
    return defaults
  }
}
