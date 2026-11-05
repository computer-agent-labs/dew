import AppKit
import DewCore

/// Tweak records: Settings › Tweaks shows once there's a tweak, lists each with its
/// switch and versions, removes what's picked, and turns them all off and back on (the ⌥ start too); the command bar's
/// two rows follow.
extension UISuites {
  func addTweaksTests(_ s: E2ESuite) {
    s.test("tweaks: Settings › Tweaks shows once there's a tweak; a row's switch turns it off, its versions take it back, Remove takes picked ones away, and the button turns all tweaks off and back on, the ⌥ start included",
           timeout: 60, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      let before = Set(library.tweaks.map(\.id))
      ctx.onCleanup {
        env.modals.dismiss()
        for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) }
        library.setAllTweaksOff(false)
      }
      @MainActor func click(_ id: String, _ what: String, in window: NSWindow? = nil) async throws {
        let target = window ?? w
        let frame = try await ctx.visibleControl(id, in: target, what)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: target)
      }
      @MainActor func row(_ command: CommandID) -> CommandRow? { env.definition(command)?.row?(env) }

      // No tweaks: no tab, no command rows.
      for t in library.tweaks { library.removeTweak(id: t.id) }
      env.modals.present(.accountPreferences(.tweaks))
      try await ctx.waitUntil("Settings opens on General", timeout: 3) { E2EViewFrames.frame("preferences.category.General", in: w) != nil }
      ctx.expect(E2EViewFrames.frame("preferences.category.Tweaks", in: w) == nil, "no Tweaks tab without a tweak")
      ctx.expect(row(.showTweaks) == nil && row(.turnOffAllTweaks) == nil, "no tweak rows in the command bar")
      env.modals.dismiss()

      // Two tweaks, as Dew Agent would have them kept: a page tweak, and a command changed once.
      let shorts = try library.addTweak(TweakRecipe(name: "No Shorts", emoji: "🩳", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                                    steps: [.object(["hide": .object(["name": .string("Shorts")])])]),
                                        source: TweakSource(by: "Dew Agent", whileReading: "youtube.com")).get()
      let open = LiveValue.object(["open": .string("https://mail.example")])
      let morning = try library.addTweak(TweakRecipe(name: "Morning", emoji: "☀️", kind: .command, steps: [open])).get()
      _ = library.changeTweak(morning.id, to: TweakRecipe(name: "Morning, split", emoji: "☀️", kind: .command, steps: [open, open]), by: "Dew Agent")
      ctx.expectEqual(row(.showTweaks)?.subtitle, "2 tweaks", "the Tweaks row counts them")
      ctx.expectEqual(row(.turnOffAllTweaks)?.title, "Turn off all tweaks", "the command bar offers to turn them off")

      env.modals.present(.accountPreferences(.tweaks))
      let shortsID = "tweak.\(shorts.id.uuidString)", morningID = "tweak.\(morning.id.uuidString)"
      _ = try await ctx.visibleControl("preferences.row.\(shortsID)", in: w, "No Shorts' row")
      _ = try await ctx.visibleControl("preferences.category.Tweaks", in: w, "the Tweaks tab")
      ctx.capture(w, "settings-tweaks")

      // The switch: off, and still listed.
      try await click("preferences.toggle.\(shortsID)", "No Shorts' switch")
      try await ctx.waitUntil("No Shorts is off", timeout: 3) { library.tweak(withID: shorts.id)?.isOn == false }
      ctx.expect(!library.activeTweaks.contains { $0.id == shorts.id }, "and doesn't run")

      // Versions: back to version 1, kept as version 3.
      try await click("preferences.versions.\(morningID)", "Morning's versions")
      var menu: NSWindow?
      try await ctx.waitUntil("the versions open", timeout: 3) {
        menu = NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("preferences.menuCell.\(morningID).version.1", in: $0) != nil }
        return menu != nil
      }
      ctx.capture(try ctx.unwrap(menu, "the versions"), "settings-tweaks-versions")
      try await click("preferences.menuCell.\(morningID).version.1", "version 1", in: menu)
      try await ctx.waitUntil("Morning is back to version 1's recipe, as version 3", timeout: 3) {
        library.tweak(withID: morning.id).map { $0.recipe.name == "Morning" && $0.version == 3 } == true
      }

      // All off, and back on.
      try await click("preferences.button.tweaks.action", "Turn off all tweaks")
      try await ctx.waitUntil("all tweaks are off", timeout: 3) { library.tweaksOff && library.activeTweaks.isEmpty }
      ctx.expectEqual(row(.turnOffAllTweaks)?.title, "Turn tweaks back on", "and then to turn them back on")
      ctx.capture(w, "settings-tweaks-all-off")
      try await click("preferences.button.tweaks.action", "Turn tweaks back on")
      try await ctx.waitUntil("back on", timeout: 3) { !library.tweaksOff }
      ctx.expectEqual(library.activeTweaks.map(\.id), [morning.id], "No Shorts keeps its own switch")

      // The ⌥ start: off until turned back on here.
      library.tweaksHeldThisLaunch = true
      try await ctx.waitUntil("the button offers them back", timeout: 3) { E2EViewFrames.frame("preferences.button.tweaks.action", in: w) != nil }
      ctx.expect(library.activeTweaks.isEmpty, "nothing runs while held")
      try await click("preferences.button.tweaks.action", "Turn tweaks back on")
      try await ctx.waitUntil("the hold ends", timeout: 3) { !library.tweaksHeldThisLaunch && !library.tweaksOff }

      // Picked, then removed; the tab stays while it's open.
      try await click("preferences.row.\(shortsID)", "No Shorts' row")
      try await click("preferences.row.\(morningID)", "Morning's row")
      await ctx.sleep(0.3)
      try await click("preferences.button.tweaks.action", "Remove 2 tweaks")
      try await ctx.waitUntil("both went", timeout: 3) { library.tweaks.isEmpty }
      ctx.expect(E2EViewFrames.frame("preferences.category.Tweaks", in: w) != nil, "the tab stays while it's open")
      ctx.capture(w, "settings-tweaks-empty")
    }
  }
}
