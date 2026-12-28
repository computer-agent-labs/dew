#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The top bar's extensions from a launch's first frame (`ExtensionsModel.shown`): three launches on one profile,
/// `scripts/run-e2e.sh extensions-first-frame` (explicit only). The engine lists the extensions a second or more after
/// the window shows; the bar draws the list it gave last time until then.
/// - extensions-first-frame-seed: the probe extension (the run's `--load-extension`) pinned to the top bar, on a profile
///   with nothing seeded (`--e2e-no-profile-seed`): what the next launch draws is what this one saved.
/// - extensions-first-frame-check: relaunched, the bar had the pin and the puzzle as the window first showed, before the
///   engine had listed them, where they are once it has. Then one more extension kept and pinned, as one removed while
///   Dew wasn't running leaves them.
/// - extensions-first-frame-removed: relaunched again, the removed one is drawn from the first frame and leaves once the
///   engine lists the extensions without it; the puzzle's list opened before then shows the kept ones, and a click on a
///   pin then is held and runs once listed (a second click takes it back).
final class ExtensionsFirstFrameRelaunchE2ESuites: E2ESuiteProvider {
  /// The extension removed while Dew wasn't running (`extensions-first-frame-removed`).
  static let goneID = String(repeating: "g", count: 32)

  override func suites() -> [E2ESuite] {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
    return [
      E2ESuite("extensions-first-frame-seed", explicitOnly: true) { s in
        s.summary = "Extensions from the first frame, phase 1: the probe extension pinned to the top bar."
        s.test("extensions from the first frame: the probe extension pinned (phase 1)", timeout: 60, requires: shell) { ctx in
          _ = try await ctx.shell()
          let app = try ctx.unwrap(E2EDew.app, "app")
          let extensions = try ctx.unwrap(app.extensions, "extensions system")
          let workspace = try ctx.unwrap(app.currentWorkspace, "a workspace")
          let probe = try await ctx.probeExtension()
          try await ctx.waitUntil("the model has the probe extension", timeout: 15) { extensions.model.info(probe.id) != nil }
          extensions.model.setPinned(probe.id, in: workspace.id, pinned: true)
          try await ctx.waitUntil("pinned in the top bar", timeout: 5) { extensions.pillLayout(in: workspace.id).inline.contains(probe.id) }
          // A web page in front, which the next launches restore: its row in the top bar has the pin and the puzzle.
          let tab = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/a.html"), switchToTab: true), "the page")
          app.runtime.ensureBrowser(for: tab)
          try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
          try await ctx.waitUntil("it's the page in front", timeout: 5) { app.displayedPrimaryTab === tab }
          await ctx.sleep(1)   // saved before the quit, and what's kept for the next launch is written off the main thread
        }
      },
      E2ESuite("extensions-first-frame-check", explicitOnly: true) { s in
        s.summary = "Extensions from the first frame, phase 2: the pin and the puzzle drawn before the engine lists them."
        s.test("extensions from the first frame: the pin and the puzzle where they stay, before the engine lists them (phase 2)",
               timeout: 60, requires: shell) { ctx in
          let (_, w) = try await ctx.shell()
          let app = try ctx.unwrap(E2EDew.app, "app")
          let extensions = try ctx.unwrap(app.extensions, "extensions system")
          let workspace = try ctx.unwrap(app.currentWorkspace, "a workspace")
          let atShow = try ctx.unwrap(E2ELaunchInputs.extensionsAtShow, "the top bar's extensions as the window first showed")
          ctx.log("as the window showed: \(atShow.places) places, pins \(atShow.pins), listed \(atShow.listed)")
          ctx.expect(!atShow.listed, "the engine hadn't listed the extensions as the window showed (the case this checks)")
          if !extensions.model.isInstalledListCurrent { ctx.capture(w, "before-list-bar") }
          try await ctx.waitUntil("the engine has listed the extensions", timeout: 30) { extensions.model.isInstalledListCurrent }
          let probe = try await ctx.probeExtension()
          let listed = extensions.pillLayout(in: workspace.id)
          ctx.expect(listed.inline.contains(probe.id), "the pin kept from the last launch", "\(listed.inline)")
          ctx.expectEqual(atShow.pins, listed.inline, "the pins as the window showed are the listed ones")
          ctx.expectEqual(atShow.places, listed.places, "the puzzle and the pins had their places as the window showed")
          try Self.keepRemovedExtension(ctx, extensions: extensions)
        }
      },
      E2ESuite("extensions-first-frame-removed", explicitOnly: true) { s in
        s.summary = "Extensions from the first frame, phase 3: one removed while Dew wasn't running leaves the bar once listed."
        s.test("extensions from the first frame: one removed while Dew wasn't running leaves the bar once listed; early clicks (phase 3)",
               timeout: 60, requires: shell) { ctx in
          let (_, w) = try await ctx.shell()
          let app = try ctx.unwrap(E2EDew.app, "app")
          let extensions = try ctx.unwrap(app.extensions, "extensions system")
          let workspace = try ctx.unwrap(app.currentWorkspace, "a workspace")
          let atShow = try ctx.unwrap(E2ELaunchInputs.extensionsAtShow, "the top bar's extensions as the window first showed")
          ctx.log("as the window showed: \(atShow.places) places, pins \(atShow.pins), listed \(atShow.listed)")
          ctx.expect(!atShow.listed, "the engine hadn't listed the extensions as the window showed (the case this checks)")
          ctx.expect(atShow.pins.contains(Self.goneID), "the removed one drawn from the first frame", "\(atShow.pins)")
          // Before the listing (window captures): the bar as kept, the puzzle's list opened and closed, then clicks on a pin.
          let ws = workspace.id.uuidString
          @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
          @MainActor func listed() -> Bool { extensions.model.isInstalledListCurrent }
          let probeID = try ctx.unwrap(atShow.pins.first { $0 != Self.goneID }, "the probe's pin, kept")
          if !listed() { ctx.capture(w, "before-list-bar") }
          if !listed(), let puzzle = frame("extension.overflow.\(ws)") {
            let tiles = extensions.model.shownActiveExtensions(in: workspace.id).map(\.id)
            await E2EInput.click(at: NSPoint(x: puzzle.midX, y: puzzle.midY), in: w)
            await ctx.sleep(0.25)
            let stillUnlisted = !listed()
            ctx.log("the puzzle's list opened before the listing (\(stillUnlisted)): tiles \(tiles)")
            if stillUnlisted {
              ctx.expect(tiles.contains(probeID), "its list has the kept extensions", "\(tiles)")
              if let list = windowShowing("extension.overflow.list") { ctx.capture(list.0, "before-list-panel") }
            }
            await E2EInput.click(at: NSPoint(x: puzzle.midX, y: puzzle.midY), in: w)   // closes it
            await ctx.sleep(0.2)
          }
          // A click on the pin before the listing is held (checked if the engine still hadn't listed them once it landed: a
          // click after that runs at once). A second takes it back and a third holds it again, through what a click reaches,
          // at once: the listing can't come between them and their checks.
          let pin = try ctx.unwrap(frame("extension.pinned.\(ws).\(probeID)"), "the probe's pin")
          var clicked = false
          if !listed() {
            await E2EInput.click(at: NSPoint(x: pin.midX, y: pin.midY), in: w)
            clicked = true
            if !listed() {
              ctx.expect(extensions.heldClick?.id == probeID, "a click on the pin before the listing is held",
                         "held: \(extensions.heldClick?.id ?? "none")")
              extensions.togglePopup(probeID)
              ctx.expect(extensions.heldClick == nil, "a second click before the listing takes it back")
              extensions.togglePopup(probeID)
              ctx.expect(extensions.heldClick?.id == probeID, "a third holds it again")
            } else {
              ctx.log("the engine listed the extensions during the click: it ran at once")
            }
          } else {
            ctx.log("the engine listed the extensions before the pin was clicked: no held click to check")
          }
          try await ctx.waitUntil("the engine has listed the extensions", timeout: 30) { listed() }
          try await ctx.waitUntil("the removed one leaves the bar", timeout: 5) {
            !extensions.pillLayout(in: workspace.id).inline.contains(Self.goneID) && frame("extension.pinned.\(ws).\(Self.goneID)") == nil
          }
          ctx.expect(extensions.heldClick == nil, "no click is held once listed")
          if clicked {
            // Held and run once listed, or (listed during the click) run at once: the probe's popup either way.
            try await ctx.waitUntil("the probe's popup opens", timeout: 5) { extensions.popup?.extensionID == probeID }
          }
          ctx.expectEqual(extensions.pillLayout(in: workspace.id).places, atShow.places - 1, "one place fewer once listed")
          if extensions.popup != nil { extensions.closePopup() }
          await ctx.sleep(1)
          ctx.capture(w, "after-list-bar")
        }
      },
    ]
  }

  /// For the next launch: one more extension kept for the bar (with an icon) and pinned everywhere, which Chromium won't
  /// list, as an extension removed while Dew wasn't running leaves them. Written last, nothing after it in this launch.
  @MainActor static func keepRemovedExtension(_ ctx: E2EContext, extensions: ExtensionsSystem) throws {
    let directory = ctx.runner.options.dataDirectory
    // As the store saved it (its icons' small copies named), with the removed one after.
    var memory = ExtensionsBarMemory.load(from: directory)?.memory ?? ExtensionsBarMemory(installed: extensions.model.installed)
    memory.extensions.append(.init(id: goneID, name: "Removed Extension", isEnabled: true, needsPermissionApproval: false))
    let icon = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
      NSColor.systemTeal.setFill()
      NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
      return true
    }
    let png = try ctx.unwrap(icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]), "icon")
    let icons = ExtensionsBarMemory.iconDirectory(in: directory)
    try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
    try png.write(to: icons.appendingPathComponent("\(goneID).png"))
    var settings = extensions.model.settings
    settings.globalActiveIDs.append(goneID)
    settings.globalPinnedIDs.append(goneID)
    settings.pinStamps["*/\(goneID)"] = (settings.pinStamps.values.max() ?? 0) + 1
    JSONFileExtensionSettingsPersistence(url: directory.appendingPathComponent("extensions.json")).save(settings)
    memory.save(in: directory)
  }
}
