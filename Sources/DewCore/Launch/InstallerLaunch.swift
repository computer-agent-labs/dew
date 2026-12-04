import Foundation

/// A Dew opened from its installer (the mounted disk image, or a copy macOS runs from App Translocation) and the copy in
/// Applications. Sparkle can't update the installer's copy
/// (`EngineDataMarker.canUpdateInPlace`), and it opens the same data as the installed Dew, so a launch from there hands
/// off to the installed copy, asks, or offers to move. The decisions are here; `InstallerHandoff` (the app) acts on them.
public enum InstallerLaunch {
  /// An app bundle found in an Applications folder: what its Info.plist says, and whether it's running.
  public struct Copy: Equatable, Sendable {
    public var path: String
    /// Nil: no readable Info.plist or no id there.
    public var bundleID: String?
    /// `CFBundleVersion`, the publisher's build counter (`AppVersion.build`). Nil: missing or not a whole number.
    public var build: Int?
    public var running: Bool

    public init(path: String, bundleID: String?, build: Int?, running: Bool) {
      self.path = path
      self.bundleID = bundleID
      self.build = build
      self.running = running
    }
  }

  public enum Outcome: Equatable, Sendable {
    /// Start here as before: not the installer's copy, or nothing to hand off to or offer.
    case runHere
    /// The same build is installed, or a copy of this app is open: open it (bring it forward when `running`) with
    /// this launch's links and files, and quit. No prompt.
    case handOff(to: String, running: Bool)
    /// A newer build is installed and isn't open: ask whether to open it or keep using this copy (someone may want the
    /// older one on purpose). Only when this copy could open the data (`withoutChoice`).
    case askNewer(installed: String)
    /// An older build, or none: offer to copy this one to `to` (replacing the older copy there when `replacing`),
    /// then reopen from there.
    case offerMove(to: String, replacing: Bool)
  }

  /// Whether this copy runs from its installer: a read-only volume (the disk image) or App Translocation's randomized
  /// read-only place (an app opened from Downloads before it was moved). The same test as Sparkle's
  /// (`EngineDataMarker.canUpdateInPlace`).
  public static func isInstallerCopy(appPath: String, onReadOnlyVolume: Bool) -> Bool {
    !EngineDataMarker.canUpdateInPlace(appPath: appPath, onReadOnlyVolume: onReadOnlyVolume)
  }

  /// What a launch of this copy does.
  /// - `installed`: the apps found where Dew installs (`/Applications`, `~/Applications`, in that order), with any
  ///   bundle id: a copy with another id is another app, never handed off to or replaced.
  /// - `moveDestination`: where a move would put this copy when no older copy of it is installed (nil: no Applications
  ///   folder Dew can write to).
  ///
  /// The move is offered on every launch that would offer it: "Not now" isn't remembered.
  public static func decide(appPath: String, onReadOnlyVolume: Bool, bundleID: String, build: Int?,
                            installed: [Copy], moveDestination: String?) -> Outcome {
    guard isInstallerCopy(appPath: appPath, onReadOnlyVolume: onReadOnlyVolume), let build else { return .runHere }
    let here = standardized(appPath)
    // This app's other copies with a build that can be read; one without is broken or not Dew's: left alone.
    let mine = installed.filter { $0.bundleID == bundleID && $0.build != nil && standardized($0.path) != here }
    // A copy that's open holds the data folder they share (`ProfileLock`): whatever its build, this launch could only
    // show it (`SecondCopy`), so it hands off to it, links and files included.
    if let open = mine.first(where: \.running) { return .handOff(to: open.path, running: true) }
    // Among equals, the earlier folder wins (`/Applications` before `~/Applications`).
    if let same = mine.first(where: { $0.build == build }) { return .handOff(to: same.path, running: false) }
    let newer = mine.filter { $0.build! > build }
    if let newestBuild = newer.map({ $0.build! }).max(), let newest = newer.first(where: { $0.build == newestBuild }) {
      return .askNewer(installed: newest.path)
    }
    if let older = mine.first {
      return .offerMove(to: older.path, replacing: true)
    }
    guard let moveDestination else { return .runHere }
    // Something else is there (another app with Dew's name, or Dew under another bundle id): never replaced.
    if installed.contains(where: { standardized($0.path) == standardized(moveDestination) }) { return .runHere }
    return .offerMove(to: moveDestination, replacing: false)
  }

  /// `outcome`, unless it would ask about a newer copy while this one can't open the data (a newer Dew's engine or data
  /// format moved it on, `NewerEngineGuard`): "Use this one" would only end in "Your data needs a newer version of Dew",
  /// so the newer copy opens without a question, as a handoff.
  public static func withoutChoice(_ outcome: Outcome, thisCopyCanOpenData: () -> Bool) -> Outcome {
    guard case let .askNewer(path) = outcome, !thisCopyCanOpenData() else { return outcome }
    return .handOff(to: path, running: false)
  }

  /// A mounted volume, as the eject check sees it.
  public struct Volume: Equatable, Sendable {
    public var path: String
    public var readOnly: Bool
    /// A mounted disk image (DiskArbitration's device model), not a disk or a network share.
    public var diskImage: Bool
    /// The bundle ids of the apps at the volume's top level.
    public var appBundleIDs: [String]

    public init(path: String, readOnly: Bool, diskImage: Bool, appBundleIDs: [String]) {
      self.path = path
      self.readOnly = readOnly
      self.diskImage = diskImage
      self.appBundleIDs = appBundleIDs
    }
  }

  /// The volumes a Dew running from Applications ejects: Dew's installer images (a read-only disk image under
  /// `/Volumes` holding this app's bundle id) that no running app (`runningAppPaths`, their bundle paths) is opened
  /// from. Never any other volume.
  public static func ejectable(volumes: [Volume], bundleID: String, runningAppPaths: [String]) -> [String] {
    let running = runningAppPaths.map(standardized)
    return volumes.compactMap { volume in
      let root = standardized(volume.path)
      guard root.hasPrefix("/Volumes/"), volume.readOnly, volume.diskImage, volume.appBundleIDs.contains(bundleID),
            !running.contains(where: { $0 == root || $0.hasPrefix(root + "/") }) else { return nil }
      return volume.path
    }
  }

  private static func standardized(_ path: String) -> String {
    var path = (path as NSString).standardizingPath
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
  }
}
