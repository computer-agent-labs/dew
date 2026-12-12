#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The icon picked in Settings › General › Look.
/// - app-icon-pick, app-icon-kept: kept across a quit, two launches on one profile, `scripts/run-e2e.sh
///   app-icon-relaunch` (explicit only). Luna picked; relaunched, Luna is still the pick, in the Mac's settings and on
///   the Dock once the launch's first frame has passed.
/// - app-icon-finder: Finder's picture of Dew follows the pick on a bundle of its own (never the app under test).
final class AppIconE2ESuites: E2ESuiteProvider {
  /// How far `image` is from `wanted`, both drawn 32 px across: the mean difference per channel (AppKit may hand back a
  /// copy of the image).
  @MainActor static func distance(_ image: NSImage?, _ wanted: NSImage?) -> Int? {
    @MainActor func pixels(_ image: NSImage?) -> [UInt8]? {
      guard let image, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 128, bitsPerPixel: 32),
            let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      image.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
      NSGraphicsContext.restoreGraphicsState()
      return rep.bitmapData.map { Array(UnsafeBufferPointer(start: $0, count: 32 * 32 * 4)) }
    }
    guard let shown = pixels(image), let wanted = pixels(wanted) else { return nil }
    return zip(shown, wanted).map { abs(Int($0) - Int($1)) }.reduce(0, +) / shown.count
  }

  @MainActor static func looks(_ image: NSImage?, like wanted: NSImage?) -> Bool { (distance(image, wanted) ?? .max) < 4 }

  /// Which alternate's picture Finder's icon is: the nearest of them all, Light and Dark ("luna-dark"). Finder draws
  /// its own copy from the picture's icon file, so it's near the picture rather than the same.
  @MainActor static func finderShows(_ icon: NSImage, _ ctx: E2EContext) -> String? {
    let all = AppIconController.Choice.allCases.filter { $0 != .dew }.flatMap { c in
      [false, true].map { dark in ("\(c.rawValue)-\(dark ? "dark" : "light")", distance(icon, c.image(dark: dark)) ?? .max) }
    }
    ctx.log("Finder's icon from each picture: \(all.map { "\($0.0) \($0.1)" }.joined(separator: ", "))")
    return all.min { $0.1 < $1.1 }?.0
  }

  /// The Dock tile against the choice's picture.
  @MainActor static func dock(is choice: AppIconController.Choice) -> Bool {
    looks(NSApp.applicationIconImage, like: choice.image(dark: AppIconController.macIsDark))
  }

  override func suites() -> [E2ESuite] {
    [
      E2ESuite("app-icon-pick", explicitOnly: true) { s in
        s.test("Luna picked: on the Dock and in the Mac's settings", requires: [.shellDriver]) { ctx in
          let (_, _) = try await ctx.shell()
          let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
          let app = try ctx.unwrap(delegate.appState, "app state")
          let icons = AppIconController.shared
          try await ctx.waitUntil("the Dock has the launch's pick", timeout: 10) { icons.followsMacMode }
          icons.select(.luna)
          try await ctx.waitUntil("Luna on the Dock", timeout: 3) { Self.dock(is: .luna) }
          ctx.expect(app.machineDefaults.string(forKey: AppIconController.defaultsKey) == "luna", "kept for this Mac")
          try ctx.persistExpected(["app-icon": "luna"])
        }
      },
      E2ESuite("app-icon-kept", explicitOnly: true) { s in
        s.test("relaunched: Luna is still the pick, in the Mac's settings and on the Dock", requires: [.shellDriver]) { ctx in
          let (_, _) = try await ctx.shell()
          let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
          let app = try ctx.unwrap(delegate.appState, "app state")
          let icons = AppIconController.shared
          ctx.log("the Mac's settings: \(AppDelegate.profileDefaultsDomain(delegate.options))")
          ctx.expect(ctx.persistedExpected()["app-icon"] == "luna", "the first launch picked Luna")
          ctx.expect(app.machineDefaults.string(forKey: AppIconController.defaultsKey) == "luna", "still in the Mac's settings")
          ctx.expect(icons.choice == .luna, "Luna is the pick")
          try await ctx.waitUntil("the Dock has the launch's pick", timeout: 10) { icons.followsMacMode }
          try await ctx.waitUntil("Luna on the Dock", timeout: 3) { Self.dock(is: .luna) }
          icons.select(.dew)
        }
      },
      E2ESuite("app-icon-finder") { s in
        s.test("Finder's picture follows the pick and the Mac's mode, and leaves a pasted one and another's bundle alone",
               requires: [.shellDriver]) { ctx in
          let (_, _) = try await ctx.shell()
          let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
          let defaults = try ctx.unwrap(delegate.appState?.machineDefaults, "the Mac's settings")
          let icons = AppIconController.shared
          try await ctx.waitUntil("the Dock has the launch's pick", timeout: 10) { icons.followsMacMode }
          let files = FileManager.default
          let root = files.temporaryDirectory.appendingPathComponent("dew-app-icon-\(UUID().uuidString)")
          let bundle = root.appendingPathComponent("Dew.app"), locked = root.appendingPathComponent("Locked.app")
          try files.createDirectory(at: bundle, withIntermediateDirectories: true)
          try files.createDirectory(at: locked, withIntermediateDirectories: true)
          let saved = (url: AppIconController.bundleURL, writes: icons.writesBundleIcon, dark: AppIconController.macIsDarkOverride)
          ctx.onCleanup { @MainActor in
            icons.select(.dew)
            AppIconController.bundleURL = saved.url
            icons.writesBundleIcon = saved.writes
            AppIconController.macIsDarkOverride = saved.dark
            defaults.removeObject(forKey: MachineSettings.appIconOnBundleKey)
            try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? files.removeItem(at: root)
          }
          AppIconController.bundleURL = bundle
          icons.writesBundleIcon = true
          AppIconController.macIsDarkOverride = false
          // What Dew remembers putting on a bundle: its picture's name (the fingerprint is the queue's business).
          let remembered = { (url: URL) in
            AppIconBundleIcon.Remembered(stored: (defaults.dictionary(forKey: MachineSettings.appIconOnBundleKey) as? [String: String])?[url.path])?.name
          }
          let finder = { NSWorkspace.shared.icon(forFile: bundle.path) }
          let hasPicture = { (url: URL) in AppIconController.pictureFingerprint(url) != nil }
          let settled = { await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in icons.whenBundleIconSettled { done.resume() } } }
          let mars = AppIconController.Choice.mars.image(dark: false)

          // The Dock tile plug-in hears of the change (it redraws a closed Dew's tile from the Mac's settings).
          nonisolated(unsafe) var told = 0
          let heard = DistributedNotificationCenter.default().addObserver(forName: AppIconController.pickChangedName, object: nil,
                                                                          queue: .main) { _ in told += 1 }
          ctx.onCleanup { DistributedNotificationCenter.default().removeObserver(heard) }
          icons.select(.luna)
          try await ctx.waitUntil("the plug-in told", timeout: 5) { told > 0 }
          await settled()
          ctx.expectEqual(remembered(bundle), "luna-light", "Luna's Light picture on the bundle")
          ctx.expectEqual(Self.finderShows(finder(), ctx), "luna-light", "Finder shows Luna")

          AppIconController.macIsDarkOverride = true
          icons.apply()
          await settled()
          ctx.expectEqual(remembered(bundle), "luna-dark", "its Dark picture once the Mac is dark")
          ctx.expectEqual(Self.finderShows(finder(), ctx), "luna-dark", "Finder shows Luna's Dark")

          icons.select(.dew)
          await settled()
          ctx.expect(remembered(bundle) == nil && !hasPicture(bundle), "Dew's own back")

          // Picks in quick succession land in order: the last one is what Finder shows.
          icons.select(.luna)
          icons.select(.mars)
          await settled()
          ctx.expectEqual(remembered(bundle), "mars-dark", "the last of quick picks on the bundle")
          ctx.expectEqual(Self.finderShows(finder(), ctx), "mars-dark", "Finder shows the last of quick picks")
          icons.select(.luna)
          icons.select(.dew)
          await settled()
          ctx.expect(remembered(bundle) == nil && !hasPicture(bundle), "a quick pick of Dew's own clears it")

          // Someone's own picture, pasted in Get Info: an alternate doesn't replace it, and Dew's own doesn't clear it.
          ctx.expect(NSWorkspace.shared.setIcon(mars, forFile: bundle.path), "pasted Mars")
          icons.select(.luna)
          icons.select(.dew)
          await settled()
          ctx.expect(remembered(bundle) == nil, "nothing put on the bundle")
          ctx.expectEqual(Self.finderShows(finder(), ctx), "mars-light", "the pasted Mars stays")

          // Pasted over Dew's own picture: a change of mode doesn't replace it, and Dew's own doesn't clear it.
          ctx.expect(NSWorkspace.shared.setIcon(nil, forFile: bundle.path), "the pasted one taken off")
          icons.select(.luna)
          await settled()
          ctx.expectEqual(remembered(bundle), "luna-dark", "Luna on the bundle again")
          ctx.expect(NSWorkspace.shared.setIcon(mars, forFile: bundle.path), "Mars pasted over Dew's Luna")
          AppIconController.macIsDarkOverride = false
          icons.apply()
          await settled()
          ctx.expectEqual(Self.finderShows(finder(), ctx), "mars-light", "a change of mode leaves the pasted Mars")
          ctx.expect(remembered(bundle) == nil, "Dew forgets its picture once another is pasted over it")
          icons.select(.dew)
          await settled()
          ctx.expectEqual(Self.finderShows(finder(), ctx), "mars-light", "Dew's own leaves the pasted Mars")

          // A bundle they can't write: nothing is put on it.
          try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
          AppIconController.bundleURL = locked
          icons.select(.luna)
          await settled()
          ctx.expect(!hasPicture(locked) && remembered(locked) == nil, "a bundle they can't write keeps its icon")
          AppIconController.bundleURL = bundle
        }
      },
    ]
  }
}
