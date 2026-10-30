import Foundation

/// What the setup's import pages need from an importer, and nothing more: the browsers found, each with a summary; what
/// one can bring, row by row, with counts and the permission each needs; running it with progress; and what landed.
/// The app's adapter (`ImportSystemSetupImporter`) maps it onto `ImportSystem`; tests and snapshots use their own.
@MainActor
public protocol SetupImporting: AnyObject {
  /// The browsers on this Mac with something to bring, the system default first. Never brings up a macOS prompt.
  func sources() async -> [SetupImportSource]
  /// What `source` can bring, in the order the page lists it, with counts where they can be read without a prompt.
  func items(for source: SetupImportSource) async -> [SetupImportItem]
  /// Brings `kinds` over from `source`, calling `progress` as it goes; returns what landed and what didn't.
  func run(_ source: SetupImportSource, kinds: Set<SetupImportKind>,
           progress: @escaping @MainActor (SetupImportProgress) -> Void) async -> SetupImportResult
  /// System Settings where `permission` is turned on (Full Disk Access for Safari).
  func openSettings(for permission: SetupImportPermission)
}

/// A browser to import from.
public struct SetupImportSource: Identifiable, Hashable, Sendable {
  /// Stable key (`ImportBrowser.rawValue` for the app's importer).
  public var id: String
  public var name: String
  /// "3 spaces · 48 pinned · 6 favorites", "2 profiles · 184 bookmarks"; nil until known without a prompt.
  public var summary: String?
  /// The app, for its icon.
  public var appURL: URL?
  public var isSystemDefault: Bool
  /// Its sidebar lands one to one (Arc, Zen): spaces → workspaces, pinned → locked pages, favorites → applets. Picking
  /// it takes Pick your apps off the path.
  public var bringsApplets: Bool

  public init(id: String, name: String, summary: String? = nil, appURL: URL? = nil, isSystemDefault: Bool = false,
              bringsApplets: Bool = false) {
    self.id = id
    self.name = name
    self.summary = summary
    self.appURL = appURL
    self.isSystemDefault = isSystemDefault
    self.bringsApplets = bringsApplets
  }
}

/// A kind of data an import runs. Several rows can belong to one kind (Arc's spaces, pinned tabs, favorites and folders
/// are all its sidebar): their ticks move together.
public enum SetupImportKind: String, CaseIterable, Hashable, Sendable {
  /// Arc / Zen spaces, pinned tabs, favorites, folders and splits.
  case sidebar
  /// Another browser's open windows and tabs.
  case openTabs
  case bookmarks
  /// Cookies: signed in to the same sites.
  case logins
  case passwords
  case history
  case extensions
}

/// What macOS asks before a kind can be read.
public enum SetupImportPermission: String, Hashable, Sendable {
  /// The browser's "Safe Storage" Keychain item: the Mac's password, then Allow.
  case keychain
  /// Safari: Full Disk Access in System Settings.
  case fullDiskAccess
  /// macOS 27's "access data from …" for another app's folder.
  case browserData
}

/// The part of the preview a row's data lands in (its badge marks it there).
public enum SetupImportTarget: Hashable, Sendable {
  case workspaces, lockedPages, applets, folders
}

/// One row of what comes over: "Spaces → Workspaces · 3".
public struct SetupImportItem: Identifiable, Hashable, Sendable {
  public var id: String
  public var kind: SetupImportKind
  /// SF Symbol.
  public var symbol: String
  /// The source browser's word for it ("Spaces", "Pinned tabs").
  public var title: String
  /// Dew's word, when it's another ("Workspaces"); nil: the same.
  public var landsAs: String?
  /// "3", "6 months"; nil when unknown.
  public var count: String?
  /// What macOS asks before it can be read.
  public var permission: SetupImportPermission?
  /// Ticked when the page opens.
  public var isOnByDefault: Bool
  /// Where it shows in the preview (its badge and ring); nil: nowhere there.
  public var target: SetupImportTarget?

  public init(id: String, kind: SetupImportKind, symbol: String, title: String, landsAs: String? = nil, count: String? = nil,
              permission: SetupImportPermission? = nil, isOnByDefault: Bool = true, target: SetupImportTarget? = nil) {
    self.id = id
    self.kind = kind
    self.symbol = symbol
    self.title = title
    self.landsAs = landsAs
    self.count = count
    self.permission = permission
    self.isOnByDefault = isOnByDefault
    self.target = target
  }
}

/// How far an import has come.
public struct SetupImportProgress: Equatable, Sendable {
  /// 0…1.
  public var fraction: Double
  /// The kind being read now.
  public var current: SetupImportKind?
  /// Kinds already done.
  public var done: Set<SetupImportKind>

  public init(fraction: Double, current: SetupImportKind? = nil, done: Set<SetupImportKind> = []) {
    self.fraction = fraction
    self.current = current
    self.done = done
  }
}

/// What an import brought, and what it didn't.
public struct SetupImportResult: Equatable, Sendable {
  /// Kinds that landed (a kind that ran but found nothing counts too).
  public var landed: Set<SetupImportKind>
  /// Kinds that failed, with a plain reason ("Your Mac's password wasn't given").
  public var failed: [SetupImportKind: String]
  /// Applets the import added (Arc's favorites): Pick your apps is skipped when there are some.
  public var appletsAdded: Int
  /// "Imported from Arc".
  public var sourceName: String

  public init(landed: Set<SetupImportKind> = [], failed: [SetupImportKind: String] = [:], appletsAdded: Int = 0, sourceName: String) {
    self.landed = landed
    self.failed = failed
    self.appletsAdded = appletsAdded
    self.sourceName = sourceName
  }

  /// Nothing landed: the page stays, says why and offers to try again.
  public var isEmpty: Bool { landed.isEmpty }
}
