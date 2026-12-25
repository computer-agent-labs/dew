import Foundation

/// A test's own settings suite, named by a file in a temp folder so it never reaches `~/Library/Preferences`.
///
/// For a suite with a plain name, the settings service keeps a file in `~/Library/Preferences`, and
/// `removePersistentDomain(forName:)` leaves it there, empty, so every run leaves thousands of files behind for good: a
/// Mac that runs the unit tests every day ends up with hundreds of thousands of them. A suite named by a file path lives
/// in that file instead; `clear` empties one. Each test process gets a folder of its own, and the folders of runs from
/// more than a day ago are removed the first time one is made.
enum TestDefaults {
  /// A suite name nothing else uses: `label` (the test's prefix), a UUID, `.plist`, in this run's folder. Use it
  /// wherever a test would write `"label-\(UUID())"`: `UserDefaults(suiteName: TestDefaults.name("label-"))!`.
  static func name(_ label: String) -> String {
    folder.appendingPathComponent("\(label)\(UUID().uuidString).plist").path
  }

  /// Empties the suite `name` names, for a test that starts over partway through. `removePersistentDomain(forName:)`
  /// doesn't for a suite named by a path: the suite's objects keep reading the old values. Registered defaults stay,
  /// as they do after a removal.
  static func clear(_ name: String) {
    let defaults = UserDefaults(suiteName: name)!
    for key in defaults.dictionaryRepresentation().keys { defaults.removeObject(forKey: key) }
  }

  private static let folder: URL = {
    let fm = FileManager.default
    let parent = fm.temporaryDirectory.appendingPathComponent("DewTestDefaults", isDirectory: true)
    let dayAgo = Date().addingTimeInterval(-24 * 60 * 60)
    for old in (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
      let modified = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
      if let modified, modified < dayAgo { try? fm.removeItem(at: old) }
    }
    let own = parent.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: own, withIntermediateDirectories: true)
    return own
  }()
}
