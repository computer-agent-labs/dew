#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pixel sweep, area "settings": Settings' every page and the states of its
/// controls, the sign-in screens and the account rows, as window stills named
/// `pixel/settings/<surface>/<state>/<look>`. A pixel diff compares two runs' stills exactly. It
/// checks nothing about the app's behaviour: a state it can't reach is logged and left out (the diff counts it
/// missing), never a failure, so one stuck surface doesn't lose the rest.
///
/// Every still: the window's content 1200 × 680 (a test Mac's screen has no room for 760), the pointer parked in the
/// window's bottom-right corner, then 0.9 s for motion to end. A page's list is set to fixed offsets through its scroll
/// view's clip view (0, then +360 pt steps), the same every run, so a still shows the same rows unless the rows
/// themselves differ.
final class PixelSettingsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-settings", explicitOnly: true) { s in
      s.summary = "Pixel sweep: Settings, sign-in and account stills"
      let shell: Set<E2ERequirement> = [.shellDriver, .captures]

      s.test("settings: every tab, scrolled, light and dark; themes; tab and close hover", timeout: 420, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        // A tweak, so the Tweaks tab shows.
        let library = px.app.library
        let before = Set(library.tweaks.map(\.id))
        _ = library.addTweak(TweakRecipe(name: "No Shorts", emoji: "🩳", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                         steps: [.object(["hide": .object(["role": .string("region"), "name": .string("Shorts")])])]),
                             source: TweakSource(by: "Dew Agent", whileReading: "youtube.com"))
        ctx.onCleanup { for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) } }

        for look in PixelSettings.looks {
          await px.setLook(look)
          for tab in PixelSettings.tabs {
            guard await px.open(tab.category, waitFor: "preferences.category.\(tab.category.name)") else { continue }
            await px.shot("\(tab.slug)/top/\(look.name)")
            if let list = tab.list {
              for step in 1...tab.steps {
                guard await px.scroll(list, to: CGFloat(step) * PixelSettings.scrollStep) else { break }
                await px.shot("\(tab.slug)/s\(step)/\(look.name)")
              }
            }
          }
          // Hover: the Websites tab while General is chosen, then the red close button.
          if await px.open(.general, waitFor: "preferences.category.Websites") {
            await px.hover("preferences.category.Websites")
            await px.shot("frame/tab-hover/\(look.name)", park: false)
            await px.hover("preferences.close")
            await px.shot("frame/close-hover/\(look.name)", park: false)
          }
        }
        // Themes that change Settings (the accent): Magic, and custom light / dark.
        await px.setScheme(.magic)
        if await px.open(.general, waitFor: "preferences.category.General") { await px.shot("frame/theme/magic") }
        let savedCustom = px.app.customTheme
        ctx.onCleanup { px.app.customTheme = savedCustom }
        for (name, appearance) in [("custom-light", CustomTheme.Appearance.light), ("custom-dark", .dark)] {
          var theme = savedCustom
          theme.appearance = appearance
          px.app.customTheme = theme
          await px.setScheme(.custom)
          if await px.open(.general, waitFor: "preferences.category.General") { await px.shot("frame/theme/\(name)") }
        }
      }

      s.test("settings: General's rows and controls (default browser, theme cards, app icon, a switch off, a button hovered)",
             timeout: 300, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let animations = px.app.boolPreference(.enableAnimations)
        ctx.onCleanup { px.app.setBoolPreference(.enableAnimations, animations) }

        await px.setLook(PixelSettings.looks[0])
        for (name, status) in [("not-default", DefaultBrowserStatus.other), ("default", .dew)] {
          DefaultBrowser.statusOverride = status
          if await px.open(.general, waitFor: "preferences.general.list") { await px.shot("general-default-browser/\(name)/light") }
        }
        DefaultBrowser.statusOverride = .other

        // Theme cards: the chosen one follows the theme; each scheme's own still is taken with it chosen.
        for scheme in [ColorSchemeSetting.light, .dark, .system, .magic] {
          await px.setScheme(scheme)
          guard await px.open(.general, waitFor: "preferences.theme.\(scheme.rawValue)") else { continue }
          _ = await px.reveal("preferences.theme.\(scheme.rawValue)", in: "preferences.general.list")
          await px.shot("general-theme-cards/chosen-\(scheme.rawValue)/\(scheme == .dark ? "dark" : "light")")
        }
        for look in PixelSettings.looks {
          await px.setLook(look)
          guard await px.open(.general, waitFor: "preferences.general.list") else { continue }
          if await px.reveal("preferences.theme.magic", in: "preferences.general.list") {
            await px.hover("preferences.theme.magic")
            await px.shot("general-theme-cards/hover/\(look.name)", park: false)
          }
          // App icon: the second choice picked (it's put back after).
          let icons = UIAnchors.ids(prefix: "preferences.appIcon.", in: px.w)
          if icons.count > 1, await px.reveal(icons[1], in: "preferences.general.list") {
            await px.click(icons[1])
            await px.shot("general-app-icon/second-chosen/\(look.name)")
            await px.click(icons[0])
          } else {
            ctx.log("pixel: no second app icon choice (\(icons))")
          }
          // A switch off.
          px.app.setBoolPreference(.enableAnimations, false)
          if await px.open(.general, waitFor: "preferences.general.list"),
             await px.reveal("preferences.toggle.Animations", in: "preferences.general.list") {
            await px.shot("general-switch/off/\(look.name)")
          }
          px.app.setBoolPreference(.enableAnimations, animations)
          // A button hovered.
          if await px.open(.general, waitFor: "preferences.general.list"),
             await px.reveal("preferences.button.editButtons", in: "preferences.general.list") {
            await px.hover("preferences.button.editButtons")
            await px.shot("general-button/hover/\(look.name)", park: false)
          }
        }
      }

      s.test("settings: the sheets over Settings (Site Search, Website data, Agent access, Waypoints, locked pages, restart)",
             timeout: 300, requires: shell) { ctx in
        await ctx.classicSidebarSwitchShown()
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let cookies = px.app.preferences.allowThirdPartyCookies
        let (classic, ordered) = (px.app.boolPreference(.classicSidebar), px.app.boolPreference(.orderedLockedTabList))
        ctx.onCleanup {
          px.app.setBoolPreference(.allowThirdPartyCookies, cookies)
          px.app.setBoolPreference(.classicSidebar, classic)
          px.app.setBoolPreference(.orderedLockedTabList, ordered)
        }
        for look in PixelSettings.looks {
          await px.setLook(look)
          if await px.open(.siteSearch, waitFor: "preferences.siteSearch.list") {
            await px.shot("sheet-site-search/top/\(look.name)")
            if await px.scroll("preferences.siteSearch.list", to: PixelSettings.scrollStep) { await px.shot("sheet-site-search/s1/\(look.name)") }
          }
          if await px.open(.websiteSettings(.manageWebsiteData), waitFor: "preferences.sheet.dim") { await px.shot("sheet-website-data/rest/\(look.name)") }
          if await px.open(.agentAccess, waitFor: "preferences.sheet.dim") { await px.shot("sheet-agent-access/empty/\(look.name)") }
          for (name, status) in [("not-default", DefaultBrowserStatus.other), ("default", .dew)] {
            DefaultBrowser.statusOverride = status
            guard await px.open(.pagesAndLinks, waitFor: "preferences.pagesAndLinks.list") else { continue }
            if name == "not-default" { await px.shot("pages-unavailable-row/not-default/\(look.name)") }
            if await px.reveal("preferences.button.linkRules.manage", in: "preferences.pagesAndLinks.list") {
              await px.click("preferences.button.linkRules.manage")
              if await px.waitFor("preferences.sheet.waypoints") {
                await px.shot("sheet-waypoints/\(name)/\(look.name)")
              }
            }
          }
          DefaultBrowser.statusOverride = .other
          // Keep locked pages on top: its question.
          px.app.setBoolPreference(.classicSidebar, true)
          px.app.setBoolPreference(.orderedLockedTabList, false)
          if await px.open(.pagesAndLinks, waitFor: "preferences.pagesAndLinks.list"),
             await px.reveal("preferences.toggle.Auto-order locked pages", in: "preferences.pagesAndLinks.list") {
            await px.click("preferences.toggle.Auto-order locked pages")
            if await px.waitFor("modal.button.Organize my pinned pages") { await px.shot("sheet-locked-pages/ask/\(look.name)") }
          }
          px.app.setBoolPreference(.classicSidebar, classic)
          // Third-party cookies: "Preferences changed".
          px.app.setBoolPreference(.allowThirdPartyCookies, cookies)
          if await px.open(.websiteSettings(.settings), waitFor: "preferences.websites.list"),
             await px.reveal("preferences.toggle.Third-party cookies", in: "preferences.websites.list") {
            await px.click("preferences.toggle.Third-party cookies")
            if await px.waitFor("modal.button.Later") { await px.shot("sheet-restart/ask/\(look.name)") }
          }
          px.app.setBoolPreference(.allowThirdPartyCookies, cookies)
        }
      }

      s.test("settings: Share usage stats' info button opens What Dew shares over Settings", timeout: 180, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        // As a new account (design rule P2): Classic sidebar off.
        let classic = px.app.boolPreference(.classicSidebar)
        ctx.onCleanup { px.app.setBoolPreference(.classicSidebar, classic) }
        px.app.setBoolPreference(.classicSidebar, false)
        for look in PixelSettings.looks {
          await px.setLook(look)
          let opened = await px.open(.general, waitFor: "preferences.general.list")
          ctx.expect(opened, "Settings › General opens")
          let row = await px.reveal("preferences.info.Share usage stats", in: "preferences.general.list")
          ctx.expect(row, "Share usage stats has its info button")
          guard row else { continue }
          await px.shot("general-usage-stats-row/\(look.name)")
          await px.click("preferences.info.Share usage stats")
          let sheet = await px.waitFor("preferences.sheet.usageStats")
          ctx.expect(sheet, "the info button opens What Dew shares over Settings")
          if sheet { await px.shot("sheet-usage-stats/\(look.name)") }
          ctx.expect(px.env.modals.shownSettingsSheetID == "usageStats", "Settings says its sheet is What Dew shares")
        }
      }

      // Settings › AI's rows: the AI settings' tests.
      s.addTests(at: "settings.aiRows")

      s.test("settings: Shortcuts while recording keys", timeout: 180, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let env = px.env
        ctx.onCleanup { env.keyboard.recording = nil }
        for look in PixelSettings.looks {
          await px.setLook(look)
          guard await px.open(.shortcuts, waitFor: "preferences.shortcuts.list") else { continue }
          let rows = UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: px.w)
          guard let first = rows.first else { ctx.log("pixel: no Shortcuts rows"); continue }
          env.keyboard.recording = (CommandID(String(first.dropFirst("preferences.shortcuts.row.".count))), nil)
          await px.shot("shortcuts-row/recording/\(look.name)")
          ctx.log("pixel: recording: key window \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"), app active \(NSApp.isActive), "
                  + "Settings' window key \(px.w.isKeyWindow)")
          env.keyboard.recording = nil
        }
      }

      s.test("settings: signed in against the mock backend (Account, profile), the sign-in modal's steps", timeout: 300,
             requires: shell.union([.fixtures])) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let backend = try E2EDew.backend(ctx)
        try await E2EDew.resetMock(ctx)
        ctx.onCleanup { backend.account.logOut() }
        backend.account.logOut()

        // Signed out: the Account tab is in the first test; here the sign-in modal's steps.
        for look in PixelSettings.looks {
          await px.setLook(look)
          backend.account.logOut()
          px.env.modals.present(.signIn)
          await px.shot("signin-modal/start/\(look.name)")
          // At Dew's shortest window the step shows on its own, without the logo and the footer.
          let frame = px.w.frame
          px.w.setContentSize(NSSize(width: px.w.contentLayoutRect.width, height: Metrics.windowMinSize.height))
          await px.shot("signin-modal/short-window/\(look.name)")
          px.w.setFrame(frame, display: true)
          let email = "pixel-\(look.name)@example.com"
          try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": email, "name": "Pixel Tester"])
          await backend.account.signIn(email: email)
          if backend.account.signInStep == .waitingForCode(email: email) {
            await px.shot("signin-modal/check-email/\(look.name)")
            await backend.account.submitCode("000000")
            await px.shot("signin-modal/wrong-code/\(look.name)")
          } else {
            ctx.log("pixel: no code step (\(backend.account.signInStep))")
          }
          px.env.modals.dismiss()
          await ctx.sleep(0.4)
          // A new account: the name it's asked for.
          backend.account.logOut()
          let fresh = "pixel-new-\(look.name)@example.com"
          px.env.modals.present(.signIn)
          await backend.account.signIn(email: fresh)
          if backend.account.signInStep == .waitingForCode(email: fresh) {
            await backend.account.submitCode(try await E2EDew.mailedCode(ctx, email: fresh))
            if backend.account.signInStep == .askForName { await px.shot("signin-modal/ask-name/\(look.name)") }
          }
          px.env.modals.dismiss()
          await ctx.sleep(0.4)
        }

        // The member card's mascot comes from the user id and its stamp from the first sign-in: pinned, so every run
        // draws the same card (the mock's random id gave each run its own mascot). 1 Oct 2026, 12:00 UTC.
        try await E2EDew.signIn(ctx, email: "pixel@example.com", name: "Pixel Tester",
                                pinned: ("0E2E0000-0000-4000-8000-000000000142", 1_790_856_000_000))
        for look in PixelSettings.looks {
          await px.setLook(look)
          if await px.open(.account, waitFor: "preferences.account.list") {
            await px.shot("account-signed-in/top/\(look.name)")
            if await px.scroll("preferences.account.list", to: PixelSettings.scrollStep) { await px.shot("account-signed-in/s1/\(look.name)") }
          }
          px.env.modals.dismiss()
          await ctx.sleep(0.4)
          px.env.modals.present(.profileView)
          await px.shot("profile-modal/signed-in/\(look.name)")
          px.env.modals.dismiss()
          await ctx.sleep(0.4)
        }
      }

      s.test("settings: more states (the custom theme's card chosen, every tweak off, sign-in as a sheet over Account)",
             timeout: 240, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let library = px.app.library
        let before = Set(library.tweaks.map(\.id))
        _ = library.addTweak(TweakRecipe(name: "No Shorts", emoji: "🩳", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                         steps: [.object(["hide": .object(["role": .string("region"), "name": .string("Shorts")])])]),
                             source: TweakSource(by: "Dew Agent", whileReading: "youtube.com"))
        ctx.onCleanup {
          library.setAllTweaksOff(false)
          for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) }
        }
        let backend = try E2EDew.backend(ctx)
        ctx.onCleanup { backend.account.logOut() }
        backend.account.logOut()
        let savedCustom = px.app.customTheme
        ctx.onCleanup { px.app.customTheme = savedCustom }
        for look in PixelSettings.looks {
          // Custom, in this look's appearance: its card chosen.
          var theme = savedCustom
          theme.appearance = look.scheme == .dark ? .dark : .light
          px.app.customTheme = theme
          // What the app hands RenderBox for the Custom backdrop, and which path drew it.
          PixelShell.hookRenderBox()
          PixelShell.renderBoxLines.removeAll()
          await px.setScheme(.custom)
          if await px.open(.general, waitFor: "preferences.general.list"),
             await px.reveal("preferences.theme.custom", in: "preferences.general.list") {
            await px.shot("general-theme-cards/chosen-custom/\(look.name)")
          }
          for line in PixelShell.renderBoxLines { ctx.log("renderbox custom \(look.name): \(line)") }
          PixelShell.logGradientLayers(ctx, px.w, "custom \(look.name)")
          PixelShell.expectRenderBoxBackdrop(ctx, px.w, "custom \(look.name)")
          await PixelShell.attachRenderBoxBackdrop(ctx, px.w, "custom \(look.name)")
          // The same still with the sheet's full-window dim (its blend-mode layers) hidden, to tell the backdrop's
          // own pixels from the dim composited over them.
          if let root = px.w.contentView?.superview?.layer ?? px.w.contentView?.layer {
            var dims: [CALayer] = []
            func walk(_ l: CALayer) {
              if l.compositingFilter != nil, !l.isHidden, l.bounds.width >= px.w.frame.width - 1 { dims.append(l) }
              for s in l.sublayers ?? [] { walk(s) }
            }
            walk(root)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for l in dims { l.isHidden = true }
            CATransaction.commit()
            ctx.log("pixel nodim custom \(look.name): \(dims.count) dim layer(s) hidden")
            await px.shot("general-theme-cards/chosen-custom-nodim/\(look.name)", park: false)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for l in dims { l.isHidden = false }
            CATransaction.commit()
          }
          await px.setLook(look)
          library.setAllTweaksOff(true)
          if await px.open(.tweaks, waitFor: "preferences.category.Tweaks") { await px.shot("tweaks-all-off/top/\(look.name)") }
          library.setAllTweaksOff(false)
          if await px.open(.account, waitFor: "preferences.account.list"),
             await px.reveal("preferences.button.account.signIn", in: "preferences.account.list") {
            await px.click("preferences.button.account.signIn")
            if await px.waitFor("preferences.sheet.signIn") { await px.shot("signin-sheet/start/\(look.name)") }
          }
        }
      }

      s.test("settings: missing states (Hindsight paused, the other shortcut style, a clash, the signed-out window's card)",
             timeout: 300, requires: shell.union([.fixtures])) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let env = px.env
        // Hindsight on and paused until 23:59 today (a fixed time, the same in both runs).
        if let hindsight = env.context.hindsight {
          let saved = hindsight.preferences.settings
          ctx.onCleanup { hindsight.preferences.settings = saved }
          var paused = saved
          paused.isOn = true
          paused.pausedUntil = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_400 - 60)
          hindsight.preferences.settings = paused
          for look in PixelSettings.looks {
            await px.setLook(look)
            if await px.open(.dewAgent, waitFor: "preferences.dewAgent.list"),
               await px.reveal("preferences.hindsight.switch", in: "preferences.dewAgent.list") {
              await px.shot("ai-hindsight/paused/\(look.name)")
            }
          }
        } else {
          ctx.log("pixel: no Hindsight in this build")
        }
        // Shortcuts: the classic style; then a clash (Go to Quick on New workspace's keys).
        let store = env.shortcuts
        let mode = env.settings.settings.shortcutMappingMode
        ctx.onCleanup {
          env.setMappingMode(mode)
          store.resetAll()
        }
        for look in PixelSettings.looks {
          await px.setLook(look)
          env.setMappingMode(mode == .modern ? .classic : .modern)
          if await px.open(.shortcuts, waitFor: "preferences.shortcuts.list") { await px.shot("shortcuts-style/other/\(look.name)") }
          env.setMappingMode(mode)
          store.setShortcuts(store.shortcuts(for: .createWorkspace), for: .goToQuick)
          if await px.open(.shortcuts, waitFor: "preferences.shortcuts.list") { await px.shot("shortcuts-clash/shown/\(look.name)") }
          store.resetAll()
        }
        // The signed-out window's card at rest (no intro), as DewAccountTests shows it.
        let backend = try E2EDew.backend(ctx)
        let (gate, onboarding) = (px.app.enforcesAccountGate, px.app.onboarding)
        let frame = px.w.frame
        ctx.onCleanup {
          px.app.enforcesAccountGate = gate
          px.app.onboarding = onboarding
          backend.account.resetSignIn()
          backend.account.logOut()
          px.w.setFrame(frame, display: true)
          px.app.refreshDisplayedTabs(immediately: true)
        }
        env.modals.dismiss()
        backend.account.logOut()
        px.app.onboarding = nil
        px.app.enforcesAccountGate = true
        if await px.waitFor("signin.welcomeReady", timeout: 12) {
          for look in PixelSettings.looks {
            px.app.colorScheme = look.scheme
            await ctx.sleep(1.2)
            await px.shot("signed-out-card/rest/\(look.name)")
          }
        }
      }

      s.test("settings: motion (Settings opening, a tab switch, a switch sliding), the app's motion 8× as long, a frame every 50 ms",
             timeout: 240, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let factor = Motion.factor
        ctx.onCleanup { Motion.factor = factor }
        await px.setLook(PixelSettings.looks[0])
        Motion.factor = factor * 8
        @MainActor func frames(_ surface: String, _ count: Int) async {
          for f in 0..<count {
            await ctx.sleep(f == 0 ? 0.001 : 0.05)
            ctx.capture(px.w, "pixel/settings/motion-\(surface)/" + String(format: "f%02d-light", f))
          }
        }
        if let content = px.w.contentView { await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 6, y: 6), in: px.w) }
        do {
          px.env.modals.dismiss()
          await ctx.sleep(1.5)
          px.env.modals.present(.accountPreferences(.general))
          await frames("open", 8)
        }
        await ctx.sleep(2)
        if UIAnchors.visibleFrame("preferences.category.AI", in: px.w) != nil {
          await px.click("preferences.category.AI")
          await frames("tab-switch", 6)
        }
        await ctx.sleep(2)
        if await px.open(.general, waitFor: "preferences.general.list"),
           await px.reveal("preferences.toggle.Fewer hints", in: "preferences.general.list") {
          await ctx.sleep(1.5)
          await px.click("preferences.toggle.Fewer hints")
          await frames("switch-slide", 6)
          await ctx.sleep(2)
          await px.click("preferences.toggle.Fewer hints")
        }
        Motion.factor = factor
      }

      s.test("settings: real-screen rows (a tooltip, the recording popover, a held switch) as the app's own windows",
             timeout: 240, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let env = px.env
        ctx.onCleanup { env.keyboard.recording = nil }
        @MainActor func overlay(_ kind: String) -> NSWindow? {
          // The bubble itself (a popover's shadow is a window of its own that never takes the keys).
          NSApp.windows.first { $0 !== px.w && $0.isVisible && String(describing: type(of: $0)).contains(kind)
            && (kind != "Popover" || $0.canBecomeKey) }
        }
        for look in PixelSettings.looks {
          await px.setLook(look)
          // The sheet's ✕ tooltip ("Close").
          if await px.open(.siteSearch, waitFor: "preferences.sheet.close") {
            await px.hover("preferences.sheet.close")
            _ = await px.poll(4) { overlay("ToolTip") != nil }
            await ctx.sleep(0.4)
            await px.shot("tooltip/sheet-close/\(look.name)", park: false)
            if let tip = overlay("ToolTip") { ctx.capture(tip, "pixel/settings/tooltip/sheet-close-bubble/\(look.name)") }
          }
          // The recording popover's own window.
          if await px.open(.shortcuts, waitFor: "preferences.shortcuts.list"),
             let first = UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: px.w).first {
            env.keyboard.recording = (CommandID(String(first.dropFirst("preferences.shortcuts.row.".count))), nil)
            _ = await px.poll(4) { overlay("Popover") != nil }
            await ctx.sleep(0.6)
            // Which window has the keys (a popover that takes them leaves Settings drawn inactive behind it).
            ctx.log("pixel: recording popover: key window \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"), app active \(NSApp.isActive), "
                    + "Settings' window key \(px.w.isKeyWindow), popover key \(overlay("Popover")?.isKeyWindow.description ?? "no popover")")
            if let popover = overlay("Popover") { ctx.capture(popover, "pixel/settings/shortcuts-row/recording-popover/\(look.name)") }
            env.keyboard.recording = nil
          }
          // A switch held down (mouse down, not up yet).
          if await px.open(.general, waitFor: "preferences.general.list"),
             await px.reveal("preferences.toggle.Fewer hints", in: "preferences.general.list"),
             let f = UIAnchors.visibleFrame("preferences.toggle.Fewer hints", in: px.w) {
            let gesture = await E2EDragGesture.begin(at: NSPoint(x: f.midX, y: f.midY), in: px.w, hold: 0.3)
            await ctx.sleep(0.3)
            ctx.capture(px.w, "pixel/settings/general-switch/pressed/\(look.name)")
            await gesture.release()
            await ctx.sleep(0.8)
            // A click toggled it: put it back.
            await px.click("preferences.toggle.Fewer hints")
          }
        }
      }

      s.test("settings: Acknowledgements", timeout: 120, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        for look in PixelSettings.looks {
          await px.setLook(look)
          px.env.run(.openAcknowledgements)
          await ctx.sleep(1.2)
          await px.shot("acknowledgements/top/\(look.name)")
        }
      }

      // Last: the profile it makes stays for the rest of the run.
      s.test("settings: Profiles with two profiles", timeout: 120, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        _ = px.app.actions.createProfile(name: "Work")
        for look in PixelSettings.looks {
          await px.setLook(look)
          if await px.open(.profiles, waitFor: "preferences.category.Profiles") { await px.shot("profiles-two/top/\(look.name)") }
        }
      }

      // Archived Workspaces with one card: at rest, hovered, and its trash hovered (the title and pages struck
      // through). The cards have no E2E frame tags, and at rest the card's live content (the trash) is out of the
      // accessibility tree: the card is found by its "archived …" line above it (12 pt clock and 4 pt in front, 5 pt
      // below it), else at its place in the pinned 1200 × 680 window.
      s.test("settings: Archived Workspaces, a card at rest, hovered, its trash hovered", timeout: 180, requires: shell) { ctx in
        let px = try await PixelSettings(ctx)
        defer { px.finish() }
        let (d, _) = try await ctx.shell()
        let id = await d.e2eCreateWorkspace(title: "Weekend Trip")
        ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: id) }
        let urls = ["maps", "hotel", "packing-list"].map { URL(string: "https://example.com/trip/\($0)")! }
        _ = await d.e2eCreateTabs(urls: urls, parents: [nil, 0, nil], workspaceID: id)
        let ws = try ctx.unwrap(px.app.library.workspaces.first { $0.id.uuidString == id }, "the workspace")
        px.app.actions.archiveWorkspace(ws)
        // A fixed age, so every run says the same ("archived 3 days ago").
        ws.archivedTimestamp = Date().addingTimeInterval(-3 * 86_400 - 3_600)
        for look in PixelSettings.looks {
          await px.setLook(look)
          px.env.modals.present(.archivedWorkspaces)
          await ctx.sleep(1.0)
          let height = px.w.frame.height
          var card = NSRect(x: 225, y: height - 181 - 500, width: 300, height: 500)
          if await px.poll(3, { E2EAXDump.frame(text: "archived 3 days ago", in: px.w) != nil }),
             let line = E2EAXDump.frame(text: "archived 3 days ago", in: px.w) {
            card.origin = NSPoint(x: line.minX - 16, y: line.minY - 5 - 500)
          } else {
            ctx.log("pixel: no \"archived 3 days ago\" in the accessibility tree; the card at its pinned place")
          }
          ctx.log("pixel: archived card at \(card)")
          await px.shot("archived/rest/\(look.name)")
          // On the card, over its pages, then on the trash (36 × 36, 20 pt in from the card's bottom-right).
          await E2EInput.hover(to: NSPoint(x: card.midX, y: card.maxY - 120), in: px.w)
          await px.shot("archived/card-hover/\(look.name)", park: false)
          await E2EInput.hover(to: NSPoint(x: card.maxX - 20 - 18, y: card.minY + 20 + 18), in: px.w)
          await px.shot("archived/trash-hover/\(look.name)", park: false)
        }
      }
    }]
  }
}

/// The sweep's driver: one Settings still at a time.
@MainActor
final class PixelSettings {
  struct Look { let name: String; let scheme: ColorSchemeSetting }
  struct Tab { let slug: String; let category: PreferencesCategory; let list: String?; let steps: Int }

  /// A sheet of Settings shot whole over its page: its slug, its id, its page's list (the scroll), how it's made.
  typealias Sheet = (slug: String, id: String, list: String?, make: () -> SettingsSheet?)
  /// Settings › AI's sheets, from the AI settings' tests' provider (`PixelSettingsAIParts`); none in a build without AI.
  static var aiSheets: (@MainActor (PixelSettings, DewBackend) async -> [Sheet])?

  static let looks = [Look(name: "light", scheme: .light), Look(name: "dark", scheme: .dark)]
  static let scrollStep: CGFloat = 360
  static let tabs: [Tab] = [
    Tab(slug: "general", category: .general, list: "preferences.general.list", steps: 3),
    Tab(slug: "ai", category: .dewAgent, list: "preferences.dewAgent.list", steps: 3),
    Tab(slug: "pages-and-links", category: .pagesAndLinks, list: "preferences.pagesAndLinks.list", steps: 2),
    Tab(slug: "websites", category: .websiteSettings(.settings), list: "preferences.websites.list", steps: 2),
    Tab(slug: "passwords", category: .passwordManager, list: nil, steps: 0),
    Tab(slug: "profiles", category: .profiles, list: nil, steps: 0),
    Tab(slug: "shortcuts", category: .shortcuts, list: "preferences.shortcuts.list", steps: 3),
    Tab(slug: "tweaks", category: .tweaks, list: nil, steps: 0),
    Tab(slug: "account", category: .account, list: "preferences.account.list", steps: 1),
    Tab(slug: "advanced", category: .advanced, list: "preferences.advanced.list", steps: 2),
  ]

  let ctx: E2EContext
  let w: NSWindow
  let app: AppState
  let env: CommandEnvironment
  private let savedScheme: ColorSchemeSetting
  private let savedSize: NSSize?

  init(_ ctx: E2EContext) async throws {
    self.ctx = ctx
    let (_, w) = try await ctx.shell()
    self.w = w
    app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    savedScheme = app.colorScheme
    savedSize = w.contentView?.bounds.size
    // 1200 × 680: the most a test Mac's 1280 × 800 screen leaves whole (760 was cut to 698 or 696).
    w.setContentSize(NSSize(width: 1200, height: 680))
    // A 2x run (`DEW_E2E_PIXEL_2X=1`): on the Retina screen made for it, as the Dew Agent sweep's window (it ignored the switch
    // and captured at 1x).
    if let screen = await PixelScreen.twoX(ctx) {
      let content = NSRect(x: screen.frame.minX + 20, y: screen.frame.minY + 40, width: 1200, height: 680)
      w.setFrame(w.frameRect(forContentRect: content), display: true)
    }
    await ctx.sleep(0.5)
    ctx.log("pixel: window content \(w.contentView?.bounds.size ?? .zero)")
  }

  func finish() {
    env.modals.dismiss()
    DefaultBrowser.statusOverride = nil
    app.colorScheme = savedScheme
    if let savedSize { w.setContentSize(savedSize) }
  }

  func setLook(_ look: Look) async { await setScheme(look.scheme) }

  func setScheme(_ scheme: ColorSchemeSetting) async {
    env.modals.dismiss()
    app.colorScheme = scheme
    await ctx.sleep(0.8)
  }

  /// Settings at `category`, opened afresh; false (logged) when `id` doesn't show.
  func open(_ category: PreferencesCategory, waitFor id: String) async -> Bool {
    env.modals.dismiss()
    await ctx.sleep(0.3)
    env.modals.present(.accountPreferences(category))
    return await waitFor(id)
  }

  func waitFor(_ id: String, timeout: TimeInterval = 4) async -> Bool {
    if await poll(timeout, { UIAnchors.frame(id, in: self.w) != nil }) { return true }
    ctx.log("pixel: \(id) never showed")
    return false
  }

  /// Until `condition` holds or `timeout` passes, without recording a failure: a state this run can't reach is a
  /// missing still in the diff, never a failed test.
  func poll(_ timeout: TimeInterval, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      if condition() { return true }
      await ctx.sleep(0.05)
    }
    return condition()
  }

  /// Parks the pointer, lets motion end, captures as `pixel/settings/<name>`.
  func shot(_ name: String, park: Bool = true) async {
    if park, let content = w.contentView { await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 6, y: 6), in: w) }
    await ctx.sleep(0.9)
    w.displayIfNeeded()
    CATransaction.flush()
    await ctx.sleep(0.15)
    ctx.capture(w, "pixel/settings/\(name)")
    // Where each tagged control is, to the hundredth of a point, so a difference can be told apart as layout (the
    // frames differ) or drawing (the frames agree).
    if name.hasSuffix("/light"), name.contains("top") || name.hasPrefix("signin") {
      let frames = UIAnchors.ids(prefix: "preferences.", in: w).compactMap { id -> String? in
        guard let f = UIAnchors.frame(id, in: w) else { return nil }
        return String(format: "%@=%.2f,%.2f,%.2f,%.2f", id, f.minX, f.minY, f.width, f.height)
      }
      ctx.log("pixel frames \(name): " + frames.joined(separator: " | "))
    }
  }

  /// The pointer over `id`'s middle; the still after it is taken with `park: false`.
  func hover(_ id: String) async {
    guard let f = UIAnchors.visibleFrame(id, in: w) ?? UIAnchors.frame(id, in: w) else { ctx.log("pixel: can't hover \(id)"); return }
    await E2EInput.hover(to: NSPoint(x: f.midX, y: f.midY), in: w)
    await ctx.sleep(0.5)
  }

  func click(_ id: String) async {
    guard let f = UIAnchors.visibleFrame(id, in: w) else { ctx.log("pixel: can't click \(id)"); return }
    await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
    await ctx.sleep(0.4)
  }

  /// Brings `id` into its list's sight (the list's own scroll, as a person would), false when it never shows.
  func reveal(_ id: String, in list: String) async -> Bool {
    guard await poll(1.5, { UIAnchors.frame(id, in: self.w) != nil }) else {
      ctx.log("pixel: no \(id) in \(list)")
      return false
    }
    do {
      _ = try await ctx.visibleControl(id, in: w, id, scrollingIn: list)
      return true
    } catch {
      ctx.log("pixel: \(id) not in sight in \(list)")
      return false
    }
  }

  /// Sets `list`'s scroll view to `offset` points from its top (clamped to the end); false when it's already at its
  /// end before this offset (nothing new to show) or there's no scroll view.
  func scroll(_ list: String, to offset: CGFloat) async -> Bool {
    guard let frame = UIAnchors.frame(list, in: w) else { ctx.log("pixel: no \(list)"); return false }
    guard let scroll = Self.scrollView(covering: frame, in: w) else { ctx.log("pixel: no scroll view under \(list)"); return false }
    let clip = scroll.contentView
    guard let document = scroll.documentView else { return false }
    let maxOffset = max(0, document.frame.height - clip.bounds.height)
    let previous = offset - Self.scrollStep
    guard previous < maxOffset - 0.5 else { return false }
    let fromTop = min(offset, maxOffset)
    let y = document.isFlipped ? fromTop : maxOffset - fromTop
    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
    scroll.reflectScrolledClipView(clip)
    ctx.log("pixel: \(list) at \(fromTop) of \(maxOffset) (\(type(of: scroll)))")
    await ctx.sleep(0.3)
    return true
  }

  /// The scroll view whose visible part matches `frame` (window coordinates) best.
  static func scrollView(covering frame: NSRect, in window: NSWindow) -> NSScrollView? {
    guard let root = window.contentView?.superview ?? window.contentView else { return nil }
    var best: (NSScrollView, CGFloat)?
    func walk(_ view: NSView) {
      if let s = view as? NSScrollView, !s.isHiddenOrHasHiddenAncestor {
        let r = s.convert(s.bounds, to: nil)
        let overlap = r.intersection(frame)
        if !overlap.isNull, overlap.width > 0 {
          let score = overlap.width * overlap.height - abs(r.width * r.height - frame.width * frame.height)
          if best == nil || score > best!.1 { best = (s, score) }
        }
      }
      for sub in view.subviews { walk(sub) }
    }
    walk(root)
    return best?.0
  }
}
