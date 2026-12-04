import XCTest
@testable import DewCore

/// Dew opened from its installer (the mounted disk image, or a translocated copy): what a launch does, and which
/// volumes a Dew in Applications ejects.
final class InstallerLaunchTests: XCTestCase {
  private typealias Copy = InstallerLaunch.Copy
  private let id = "com.dewbrowser.macos"
  private let image = "/Volumes/Dew/Dew.app"
  private let apps = "/Applications/Dew.app"
  private let home = "/Users/x/Applications/Dew.app"

  func testWhatALaunchFromTheInstallerDoes() {
    let translocated = "/private/var/folders/ab/T/AppTranslocation/1234/d/Dew.app"
    // (label, app path, read-only volume, installed copies, outcome); this copy is build 10.
    let cases: [(String, String, Bool, [Copy], InstallerLaunch.Outcome)] = [
      ("installed copy: runs as it is", apps, false, [], .runHere),
      ("a writable copy elsewhere: not the installer", "/Users/x/Desktop/Dew.app", false,
       [Copy(path: apps, bundleID: id, build: 10, running: false)], .runHere),
      ("same build in Applications: silent handoff", image, true,
       [Copy(path: apps, bundleID: id, build: 10, running: false)], .handOff(to: apps, running: false)),
      ("translocated counts as the installer", translocated, false,
       [Copy(path: apps, bundleID: id, build: 10, running: false)], .handOff(to: apps, running: false)),
      ("same build open: brought forward", image, true,
       [Copy(path: apps, bundleID: id, build: 10, running: true)], .handOff(to: apps, running: true)),
      ("same build in ~/Applications too: /Applications first", image, true,
       [Copy(path: apps, bundleID: id, build: 10, running: false), Copy(path: home, bundleID: id, build: 10, running: false)],
       .handOff(to: apps, running: false)),
      ("newer build: asked, never handed off silently", image, true,
       [Copy(path: apps, bundleID: id, build: 12, running: false)], .askNewer(installed: apps)),
      ("newest of two newer copies", image, true,
       [Copy(path: apps, bundleID: id, build: 11, running: false), Copy(path: home, bundleID: id, build: 13, running: false)],
       .askNewer(installed: home)),
      ("a newer copy that's open holds the data: handed off to", image, true,
       [Copy(path: apps, bundleID: id, build: 12, running: true)], .handOff(to: apps, running: true)),
      ("an older copy that's open: handed off to, no move", image, true,
       [Copy(path: apps, bundleID: id, build: 8, running: true)], .handOff(to: apps, running: true)),
      ("older build: move replaces it", image, true,
       [Copy(path: apps, bundleID: id, build: 8, running: false)], .offerMove(to: apps, replacing: true)),
      ("none installed: move to the destination", image, true, [], .offerMove(to: apps, replacing: false)),
      ("Dew under another bundle id is another app: never replaced", image, true,
       [Copy(path: apps, bundleID: "com.dewbrowser.macos.dev", build: 10, running: true)], .runHere),
      ("another id elsewhere doesn't block the move", image, true,
       [Copy(path: "/Applications/Other.app", bundleID: "com.example.other", build: 99, running: true)],
       .offerMove(to: apps, replacing: false)),
      ("a copy whose build can't be read is left alone", image, true,
       [Copy(path: apps, bundleID: id, build: nil, running: false)], .runHere),
    ]
    for (label, path, readOnly, installed, expected) in cases {
      let outcome = InstallerLaunch.decide(appPath: path, onReadOnlyVolume: readOnly, bundleID: id, build: 10,
                                           installed: installed, moveDestination: apps)
      XCTAssertEqual(outcome, expected, label)
    }
    XCTAssertEqual(InstallerLaunch.decide(appPath: image, onReadOnlyVolume: true, bundleID: id, build: 10, installed: [],
                                          moveDestination: nil), .runHere,
                   "no Applications folder Dew can write to: runs here")
    XCTAssertEqual(InstallerLaunch.decide(appPath: image, onReadOnlyVolume: true, bundleID: id, build: nil,
                                          installed: [Copy(path: apps, bundleID: id, build: 10, running: false)],
                                          moveDestination: apps), .runHere,
                   "a build with no number (a local build) compares with nothing")
  }

  /// A newer copy in Applications whose data this one can't open (a newer engine or data format): no "Use this one",
  /// the newer copy opens instead. Every other outcome stays as `decide` gave it.
  func testANewerCopyOpensWhenThisOneCantOpenTheData() {
    let cases: [(String, InstallerLaunch.Outcome, Bool, InstallerLaunch.Outcome)] = [
      ("data this copy can open: asked as before", .askNewer(installed: apps), true, .askNewer(installed: apps)),
      ("data only the newer copy can open: it opens", .askNewer(installed: apps), false, .handOff(to: apps, running: false)),
      ("a move still offers to replace, guard or not", .offerMove(to: apps, replacing: true), false,
       .offerMove(to: apps, replacing: true)),
      ("runs here", .runHere, false, .runHere),
    ]
    for (label, decided, canOpen, expected) in cases {
      var checked = false
      let outcome = InstallerLaunch.withoutChoice(decided) { checked = true; return canOpen }
      XCTAssertEqual(outcome, expected, label)
      if case .askNewer = decided {} else { XCTAssertFalse(checked, "\(label): the data isn't read for it") }
    }
  }

  func testOnlyDewsOwnInstallerImagesNothingRunsFromAreEjected() {
    typealias Volume = InstallerLaunch.Volume
    let volumes = [
      Volume(path: "/Volumes/Dew", readOnly: true, diskImage: true, appBundleIDs: [id]),
      Volume(path: "/Volumes/Dew 1", readOnly: true, diskImage: true, appBundleIDs: [id]),
      Volume(path: "/Volumes/Other", readOnly: true, diskImage: true, appBundleIDs: ["com.example.other"]),
      Volume(path: "/Volumes/Backup", readOnly: true, diskImage: false, appBundleIDs: [id]),
      Volume(path: "/Volumes/Scratch", readOnly: false, diskImage: true, appBundleIDs: [id]),
      Volume(path: "/", readOnly: true, diskImage: true, appBundleIDs: [id]),
    ]
    XCTAssertEqual(InstallerLaunch.ejectable(volumes: volumes, bundleID: id,
                                             runningAppPaths: ["/Volumes/Dew 1/Dew.app", "/Applications/Dew.app"]),
                   ["/Volumes/Dew"])
  }
}
