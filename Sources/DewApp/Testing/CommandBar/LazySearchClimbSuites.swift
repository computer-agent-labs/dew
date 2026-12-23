#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Lazy Search hill climb (`scripts/run-e2e.sh lsclimb --profile DIR --extra "--e2e-private-captures"`): run only by name,
/// on a copy of a large profile.
/// - `states`: the bar in fixed states, light and dark, captured to look at.
/// - `results`: queries built from the profile (its most visited sites, distinctive page titles, open pages in other
///   workspaces, workspace names) plus fixed command and search queries, typed one key at a time. It records where the
///   wanted row lands, how many keys it took to be first, and how long each key took, in `lsclimb-results.json`. That
///   file holds the profile's titles and addresses, so it is kept only on request and
///   it stays out of git.
final class LazySearchClimbSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("lsclimb", explicitOnly: true) { s in
      s.summary = "Lazy Search hill climb: the bar's states captured light and dark, and a results report on the profile's own data."
      let ui: Set<E2ERequirement> = [.shellDriver, .commandDriver]

      s.test("lsclimb: switcher (capture)", timeout: 120, requires: ui) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let bar = try LazySearchClimbBar(ctx: ctx, window: w)
        let env = bar.system.env
        let appearance = NSApp.appearance
        ctx.onCleanup { env.recentPages.cancel(); NSApp.appearance = appearance }
        @MainActor func ordered() -> [TabSummary] {
          RecentPagesSwitcher.ordered(tabs: env.context.tabs, favorites: env.context.favoriteIDs.compactMap(env.context.tab),
                                      workspaces: env.context.workspaces,
                                      currentWorkspaceID: env.context.currentWorkspaceID, activeTabID: env.context.activeTabID)
        }
        // The switcher opens only with pages to switch between: a profile with fewer than two (a fresh one) gets two
        // fixture pages, which the command track's cleanup closes.
        if ordered().count < 2 {
          for n in ["switch-a", "switch-b"] {
            _ = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": n]), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil,
                                     select: true)
          }
          try await ctx.waitUntil("two pages to switch between", timeout: 10) { ordered().count >= 2 }
        }
        for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
          env.modals.dismiss()
          try await bar.setAppearance(look)
          if let e = E2EInput.flagsChanged(.control, keyCode: 59, in: w) { E2EInput.dispatch(e) }
          if let e = E2EInput.keyEvent(.keyDown, key: .tab, modifiers: .control, in: w) { E2EInput.dispatch(e) }
          if let e = E2EInput.keyEvent(.keyUp, key: .tab, modifiers: .control, in: w) { E2EInput.dispatch(e) }
          // Revealed `RecentPagesSwitcher.revealDelay` after it opens; posted events reach it on the queue's next turns.
          try await ctx.waitUntil("holding Control shows the switcher", timeout: 2) { env.recentPages.isVisible }
          try await bar.settle("switcher visible")
          ctx.capture(w, "switcher-\(name)")
          if let e = E2EInput.keyEvent(.keyDown, key: .escape, modifiers: .control, in: w) { E2EInput.dispatch(e) }
          if let e = E2EInput.keyEvent(.keyUp, key: .escape, modifiers: .control, in: w) { E2EInput.dispatch(e) }
          if let e = E2EInput.flagsChanged([], keyCode: 59, in: w) { E2EInput.dispatch(e) }
          try await ctx.waitUntil("Escape cancels before Control is released", timeout: 2) { !env.recentPages.isOpen }
          let order = ordered()
          let expected = order.count > 1 ? order[1].id : order.first?.id
          if let e = E2EInput.flagsChanged(.control, keyCode: 59, in: w) { E2EInput.dispatch(e) }
          if let e = E2EInput.keyEvent(.keyDown, key: .tab, modifiers: .control, in: w) { E2EInput.dispatch(e) }
          if let e = E2EInput.keyEvent(.keyUp, key: .tab, modifiers: .control, in: w) { E2EInput.dispatch(e) }
          if let e = E2EInput.flagsChanged([], keyCode: 59, in: w) { E2EInput.dispatch(e) }
          try await ctx.waitUntil("Control release picks the previous page", timeout: 2) { env.context.activeTabID == expected }
          let revealed = await ctx.poll(timeout: RecentPagesSwitcher.revealDelay + 0.05) {
            env.recentPages.isVisible || env.recentPages.isOpen
          }
          ctx.expect(!revealed, "a quick tap never reveals the card")
        }
      }

      // Frame sequences for short clips of each feature: one capture a step, dark.
      s.test("lsclimb: flows (capture)", timeout: 600, requires: ui) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let bar = try LazySearchClimbBar(ctx: ctx, window: w)
        let env = bar.system.env
        let before = NSApp.appearance
        let agentsBefore = env.lazySearchAgents
        ctx.onCleanup { NSApp.appearance = before; env.lazySearchAgents = agentsBefore; env.recentPages.cancel() }
        try await bar.setAppearance(.darkAqua)
        var frame = 0
        @MainActor func shot(_ flow: String) { frame += 1; ctx.capture(w, String(format: "flow-%@-%02d", flow, frame)) }
        @MainActor func typeSlowly(_ text: String, _ flow: String, every: Int = 1) async throws {
          var typed = ""
          for (i, c) in text.enumerated() {
            typed.append(c)
            try await bar.type(typed)
            if (i + 1) % every == 0 || i == text.count - 1 { try await bar.settle(); shot(flow) }
          }
        }
        try await bar.open()
        let snapshot = try ctx.unwrap(bar.model?.snapshot, "the bar's snapshot")
        let otherTab = snapshot.tabs.first { $0.workspaceID != snapshot.currentWorkspaceID && !$0.title.isEmpty }
        try await bar.closeAndWait()

        try await ctx.step("site search") {
          frame = 0
          try await bar.open(); try await bar.settle(); shot("sitesearch")
          try await typeSlowly("yt", "sitesearch")
          _ = bar.model?.handleTab(); try await bar.settle(); shot("sitesearch")
          try await typeSlowly("lofi beats", "sitesearch", every: 3)
          try await bar.closeAndWait()
        }
        try await ctx.step("find a mode by its name") {
          frame = 0
          try await bar.open(); try await bar.settle()
          try await typeSlowly("wikipedia", "modename", every: 3)
          if let model = bar.model, let i = model.flatOptions.firstIndex(where: { if case .enterMode = $0.action { return true }; return false }) {
            model.highlightedIndex = i; try await bar.settle(); shot("modename")
            _ = model.handleTab(); try await bar.settle(); shot("modename")
            try await typeSlowly("ada lovelace", "modename", every: 4)
          }
          try await bar.closeAndWait()
        }
        try await ctx.step("ask dew") {
          frame = 0
          try await bar.open(); try await bar.settle()
          try await typeSlowly("what does this page say about pricing", "ask", every: 6)
          bar.model?.highlightedIndex = 1; try await bar.settle(); shot("ask")
          try await bar.closeAndWait()
          try await bar.open()
          try await typeSlowly("ask", "ask")
          _ = bar.model?.handleTab(); try await bar.settle(); shot("ask")
          try await typeSlowly("is this worth reading", "ask", every: 5)
          try await bar.closeAndWait()
        }
        try await ctx.step("agents") {
          frame = 0
          env.lazySearchAgents = {
            [LazySearchAgent(id: "a1", name: "Claude Code", status: "asks: Which card should I pay with?", tabID: otherTab?.id, isAsking: true, allowsReply: true, logo: "agent-claude"),
             LazySearchAgent(id: "a2", name: "Codex", status: "working on \(otherTab?.title ?? "a page")", tabID: otherTab?.id, isAsking: false, logo: "agent-codex"),
             LazySearchAgent(id: "a3", name: "Hermes Agent", status: "active 4 minutes ago", tabID: nil, isAsking: false, isWorking: false, logo: "agent-hermes"),
             LazySearchAgent(id: "a4", name: "OpenClaw", status: "active 20 minutes ago", tabID: nil, isAsking: false, isWorking: false, logo: "agent-openclaw"),
             LazySearchAgent(id: "a5", name: "Grok Bot", status: "stopped", tabID: nil, isAsking: false, isWorking: false, isStopped: true),
             LazySearchAgent(id: "a6", name: "Muse", status: "active 1 hour ago", tabID: nil, isAsking: false, isWorking: false)]
          }
          try await bar.open(); try await bar.settle(); shot("agents")
          try await typeSlowly("agents", "agents", every: 2)
          _ = bar.model?.handleTab(); try await bar.settle(); shot("agents")
          bar.model?.highlightedIndex = 1; try await bar.settle(); shot("agents")
          bar.model?.manualUseSecondaryAction = true; try await bar.settle(); shot("agents")
          bar.model?.manualUseSecondaryAction = false
          try await bar.closeAndWait()
          env.lazySearchAgents = agentsBefore
        }
        if let word = LazySearchClimbBar.switchWord(snapshot) {
          try await ctx.step("switch to an open page first") {
            frame = 0
            try await bar.open(); try await bar.settle()
            try await typeSlowly(word, "switch")
            try await bar.closeAndWait()
          }
        }
        if let app = LazySearchClimbBar.appWithPlaces(snapshot) {
          try await ctx.step("an app's places") {
            frame = 0
            try await bar.open(); try await bar.settle()
            try await typeSlowly(String(app.name.lowercased().prefix(4)), "app")
            if let model = bar.model, let i = model.flatOptions.firstIndex(where: { $0.action == .enterMode(.filter(.app(id: app.id, name: app.name))) }) {
              model.highlightedIndex = i; try await bar.settle(); shot("app")
            }
            bar.model?.enterMode(.filter(.app(id: app.id, name: app.name))); try await bar.settle(); shot("app")
            if let place = bar.model?.appPlaces(app.id).dropFirst(2).first {
              try await typeSlowly(String(place.name.lowercased().prefix(4)), "app")
            }
            try await bar.closeAndWait()
          }
        }
        try await ctx.step("commands") {
          frame = 0
          try await bar.open(); try await bar.settle(); shot("commands")
          _ = bar.model?.handleTab(); try await bar.settle(); shot("commands")
          try await typeSlowly("tid", "commands")
          try await bar.closeAndWait()
          try await bar.open()
          try await typeSlowly("/ spl", "commands")
          try await bar.closeAndWait()
        }
        try await ctx.step("remove a suggestion") {
          frame = 0
          try await bar.open()
          let word = try await { () async throws -> String? in
            for (_, word) in bar.distinctivePages(12) {
              try await bar.type(word)
              if bar.model?.flatOptions.contains(where: \.isRemovablePage) == true { return word }
            }
            return nil
          }()
          try await bar.closeAndWait()
          if let word {
            try await bar.open()
            try await typeSlowly(word, "remove", every: 3)
            if let model = bar.model, let i = model.flatOptions.firstIndex(where: \.isRemovablePage) {
              model.highlightedIndex = i; try await bar.settle(); shot("remove")
              model.removePage(model.flatOptions[i]); try await bar.settle(); shot("remove")
              try await bar.settle(); shot("remove")
            }
            try await bar.closeAndWait()
          }
        }
        try await ctx.step("paste and go") {
          frame = 0
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("https://www.theverge.com/tech", forType: .string)
          env.copySeen = nil
          try await bar.open(); try await bar.settle(); shot("paste")
          bar.model?.togglePin(.side); try await bar.settle(); shot("paste")
          bar.model?.togglePin(.side)
          try await bar.closeAndWait()
          env.copySeen = (NSPasteboard.general.changeCount, Date(), true)
        }
        try await ctx.step("recent pages switcher") {
          frame = 0
          try await bar.closeAndWait()
          let hasSwitcherPages = RecentPagesSwitcher.ordered(
            tabs: env.context.tabs,
            favorites: env.context.favoriteIDs.compactMap(env.context.tab),
            workspaces: env.context.workspaces,
            currentWorkspaceID: env.context.currentWorkspaceID,
            activeTabID: env.context.activeTabID
          ).count >= 2
          if let e = E2EInput.flagsChanged(.control, keyCode: 59, in: w) { E2EInput.dispatch(e) }
          defer {
            if let e = E2EInput.flagsChanged([], keyCode: 59, in: w) { E2EInput.dispatch(e) }
          }
          for step in 0..<3 {
            let prev = env.recentPages.highlightedIndex
            if let e = E2EInput.keyEvent(.keyDown, key: .tab, modifiers: .control, in: w) { E2EInput.dispatch(e) }
            if let e = E2EInput.keyEvent(.keyUp, key: .tab, modifiers: .control, in: w) { E2EInput.dispatch(e) }
            if hasSwitcherPages {
              if step == 0 {
                try await ctx.waitUntil("switcher visible", timeout: 2) { env.recentPages.isVisible }
              } else if env.recentPages.pages.count > 1 {
                try await ctx.waitUntil("switcher moved", timeout: 2) { env.recentPages.highlightedIndex != prev }
              }
            }
            try await bar.settle("switcher settled"); shot("switcher")
          }
          if let e = E2EInput.keyEvent(.keyDown, key: .escape, modifiers: .control, in: w) { E2EInput.dispatch(e) }
          if let e = E2EInput.keyEvent(.keyUp, key: .escape, modifiers: .control, in: w) { E2EInput.dispatch(e) }
        }
      }

      // The highlighted row's hints and the field's keycap chips: typing, ⌘ held, ⌥ held, ⌥
      // pinned, the pointer on the row, a Search row (no Duplicate), an open page's "Duplicate ⌘⏎", the field's
      // "⇥ Search YouTube" and Tab's bounce into it, dark and light.
      s.test("lsclimb: hints (capture)", timeout: 600, requires: ui) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let bar = try LazySearchClimbBar(ctx: ctx, window: w)
        let before = NSApp.appearance
        ctx.onCleanup { NSApp.appearance = before; LazySearchRow.forceHover = false }
        try await bar.open()
        let site = bar.topSites(1).first.map { String($0.prefix(3)) } ?? "goo"
        try await bar.closeAndWait()
        for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
          try await bar.setAppearance(look)
          try await ctx.step("hints, \(name)") {
            let tag = "hints-B1-\(name)"
            LazySearchRow.forceHover = false
            try await bar.open(); try await bar.type(site); try await bar.settle()
            ctx.capture(w, "\(tag)-typing")
            bar.model?.manualUseSecondaryAction = true; try await bar.settle()
            ctx.capture(w, "\(tag)-command")
            bar.model?.manualUseSecondaryAction = false
            // ⌥ held: its key down and tinted in the Replace chip.
            if let e = E2EInput.flagsChanged(.option, keyCode: 58, in: w) { E2EInput.dispatch(e) }
            try await ctx.waitUntil("option held", timeout: 2) { bar.system.env.keyboard.currentModifiers.contains(.option) }
            try await bar.settle()
            ctx.capture(w, "\(tag)-option")
            if let e = E2EInput.flagsChanged([], keyCode: 58, in: w) { E2EInput.dispatch(e) }
            try await ctx.waitUntil("option released", timeout: 2) { !bar.system.env.keyboard.currentModifiers.contains(.option) }
            try await bar.settle()
            bar.model?.togglePin(.side); try await bar.settle()
            ctx.capture(w, "\(tag)-locked")
            bar.model?.togglePin(.side)
            // A search: nothing to duplicate, so no "Duplicate ⌘⏎".
            try await bar.type("weather tomorrow"); try await bar.settle()
            ctx.capture(w, "\(tag)-search")
            // An open page of another workspace: "Duplicate ⌘⏎" on its row, ⌘ held presses its key in.
            if let snapshot = bar.model?.snapshot, let word = LazySearchClimbBar.switchWord(snapshot) {
              try await bar.type(word); try await bar.settle()
              // Under the top rows (Search, Ask Dew): the open page's row, highlighted.
              if let model = bar.model, let page = model.flatOptions.firstIndex(where: { $0.secondaryAction == .duplicate }) {
                model.highlightedIndex = page
              }
              try await bar.settle()
              ctx.capture(w, "\(tag)-duplicate")
              bar.model?.manualUseSecondaryAction = true; try await bar.settle()
              ctx.capture(w, "\(tag)-duplicate-command")
              bar.model?.manualUseSecondaryAction = false
            }
            // "yt": "⇥ Search YouTube" at the end of the field; Tab, and the bar presses in, springs back, and a halo of
            // YouTube's color ripples out round it.
            try await bar.type("yt"); try await bar.settle()
            ctx.capture(w, "\(tag)-tab-hint")
            // Frames of the bar off the main thread (it runs the animation), about 60 a second for 1.4 s.
            let frames = LazySearchClimbBar.recordBar(window: w, seconds: 1.4)
            _ = bar.model?.handleTab()
            // (A private run keeps them only with --e2e-private-captures, as `ctx.capture` does.)
            for (i, frame) in await frames.value.enumerated() where !E2EPrivacy.enabled || E2EPrivacy.keepsCaptures {
              if let png = E2ECapture.pngData(frame.image) {
                _ = ctx.attach(png, name: "\(tag)-site-f\(String(format: "%03d", i))-\(frame.ms)ms.png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
              }
            }
            try await bar.settle()
            ctx.capture(w, "\(tag)-site-settled")
            try await bar.closeAndWait()
            LazySearchRow.forceHover = true
            try await bar.open(); try await bar.type(site); try await bar.settle()
            ctx.capture(w, "\(tag)-pointer")
            LazySearchRow.forceHover = false
            try await bar.closeAndWait()
          }
        }
      }

      s.test("lsclimb: states (capture)", timeout: 600, requires: ui) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let bar = try LazySearchClimbBar(ctx: ctx, window: w)
        let before = NSApp.appearance
        let agentsBefore = bar.system.env.lazySearchAgents
        ctx.onCleanup { NSApp.appearance = before; bar.system.env.lazySearchAgents = agentsBefore }
        try await bar.open()
        let site = bar.topSites(1).first.map { String($0.prefix(3)) } ?? "goo"
        let snapshot = try ctx.unwrap(bar.model?.snapshot, "the bar's snapshot")
        let workspace = snapshot.visibleWorkspaces.first { $0.id != snapshot.currentWorkspaceID && $0.title.count >= 3 }
        let otherTab = snapshot.tabs.first { $0.workspaceID != snapshot.currentWorkspaceID && !$0.title.isEmpty }
        try await bar.closeAndWait()
        // Two agents as `AgentPresence` lists them: one asking on a page of another workspace, one at work here.
        let agents = [
          LazySearchAgent(id: "a1", name: "Claude Code", status: "asks: Which card should I pay with?", tabID: otherTab?.id, isAsking: true, allowsReply: true, logo: "agent-claude"),
          LazySearchAgent(id: "a2", name: "Codex", status: "working on \(otherTab?.title ?? "a page")", tabID: otherTab?.id, isAsking: false, logo: "agent-codex"),
          LazySearchAgent(id: "a3", name: "Hermes Agent", status: "active 4 minutes ago", tabID: nil, isAsking: false, isWorking: false, logo: "agent-hermes"),
          LazySearchAgent(id: "a4", name: "OpenClaw", status: "active 20 minutes ago", tabID: nil, isAsking: false, isWorking: false, logo: "agent-openclaw"),
          LazySearchAgent(id: "a5", name: "Grok Bot", status: "stopped", tabID: nil, isAsking: false, isWorking: false, isStopped: true),
          LazySearchAgent(id: "a6", name: "Muse", status: "active 1 hour ago", tabID: nil, isAsking: false, isWorking: false),
        ]
        // An open page of another workspace, by the first word of its title (switching to it comes first).
        let switchWord = LazySearchClimbBar.switchWord(snapshot)
        for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
          try await bar.setAppearance(look)
          let tag = name
          try await ctx.step("states, \(tag)") {
            bar.system.env.lazySearchAgents = agentsBefore
            try await bar.open(); try await bar.settle(); ctx.capture(w, "\(tag)-01-empty")
            try await bar.type(site); try await bar.settle(); ctx.capture(w, "\(tag)-02-site")
            try await bar.type("weather tomorrow"); try await bar.settle(); ctx.capture(w, "\(tag)-03-search")
            try await bar.type("pin"); try await bar.settle(); ctx.capture(w, "\(tag)-04-command")
            try await bar.type("the"); try await bar.settle(); ctx.capture(w, "\(tag)-05-many")
            try await bar.type("zqxj vkq"); try await bar.settle(); ctx.capture(w, "\(tag)-06-no-results")
            try await bar.type("what does this page say about pricing"); try await bar.settle(); ctx.capture(w, "\(tag)-11-ask")
            try await bar.type("summ"); try await bar.settle(); ctx.capture(w, "\(tag)-12-ai-command")
            if let workspace {
              try await bar.type(String(workspace.title.lowercased().prefix(4))); try await bar.settle(); ctx.capture(w, "\(tag)-13-workspace")
            }
            try await bar.type("")
            // Tab on the empty bar: every command.
            _ = bar.model?.handleTab(); try await bar.settle(); ctx.capture(w, "\(tag)-07-tab")
            try await bar.closeAndWait()
            try await bar.open()
            try await bar.type("/ tid"); try await bar.settle(); ctx.capture(w, "\(tag)-14-slash")
            try await bar.closeAndWait()
            try await bar.open()
            bar.model?.filter = .history; try await bar.settle(); ctx.capture(w, "\(tag)-08-history")
            try await bar.closeAndWait()
            try await bar.open()
            try await bar.type("yt"); _ = bar.model?.handleTab()
            try await bar.type("lofi beats"); try await bar.settle(); ctx.capture(w, "\(tag)-10-site-search")
            try await bar.closeAndWait()
            try await bar.open()
            try await bar.type("#"); try await bar.settle(); ctx.capture(w, "\(tag)-15-tags")
            try await bar.closeAndWait()
            try await bar.open()
            try await bar.type(site); bar.model?.togglePin(.here); try await bar.settle(); ctx.capture(w, "\(tag)-16-replace-locked")
            bar.model?.togglePin(.here)
            try await bar.closeAndWait()
            // Agents: the empty bar with one asking and one at work, then one typed by name.
            bar.system.env.lazySearchAgents = { agents }
            try await bar.open(); try await bar.settle(); ctx.capture(w, "\(tag)-17-agents")
            try await bar.type("cla"); try await bar.settle(); ctx.capture(w, "\(tag)-18-agent-typed")
            try await bar.open()
            bar.model?.enterMode(.filter(.agents)); try await bar.settle(); ctx.capture(w, "\(tag)-21-agents-mode")
            // One agent's scope: Tab on Claude Code's row, then a reply typed.
            if let model = bar.model, let i = model.flatOptions.firstIndex(where: { $0.agentID == "a1" }) {
              model.highlightedIndex = i
              _ = model.handleTab(); try await bar.settle()
              try await bar.type("the blue one"); try await bar.settle(); ctx.capture(w, "\(tag)-27-agent-scope")
            }
            try await bar.closeAndWait()
            // An app's scope: Slack when the profile has been there, else the app with the most places.
            let scoped = LazySearchClimbBar.appWithPlaces(snapshot)
            if let app = scoped {
              try await bar.open()
              try await bar.type(String(app.name.lowercased().prefix(3))); try await bar.settle(); ctx.capture(w, "\(tag)-28-app-row")
              bar.model?.enterMode(.filter(.app(id: app.id, name: app.name))); try await bar.settle(); ctx.capture(w, "\(tag)-29-app-scope")
              if let second = bar.model?.appPlaces(app.id).dropFirst().first {
                try await bar.type(String(second.name.lowercased().prefix(3))); try await bar.settle(); ctx.capture(w, "\(tag)-30-app-scope-typed")
              }
            }
            try await bar.closeAndWait()
            bar.system.env.lazySearchAgents = agentsBefore
            if let switchWord {
              try await bar.type(switchWord); try await bar.settle(); ctx.capture(w, "\(tag)-19-switch-first")
            }
            try await bar.type("youtube"); try await bar.settle(); ctx.capture(w, "\(tag)-20-mode-row")
            try await bar.type("agents"); try await bar.settle(); ctx.capture(w, "\(tag)-24-agents-keyword")
            try await bar.closeAndWait()
            try await bar.open()
            bar.model?.enterMode(.filter(.askDew)); try await bar.settle(); ctx.capture(w, "\(tag)-22-ask-mode")
            try await bar.type("is this worth reading"); try await bar.settle(); ctx.capture(w, "\(tag)-23-ask-mode-typed")
            try await bar.closeAndWait()
            // A page from history highlighted: its ✕.
            for (_, word) in bar.distinctivePages(12) {
              try await bar.type(word)
              guard let model = bar.model, let index = model.flatOptions.firstIndex(where: \.isRemovablePage) else { continue }
              model.highlightedIndex = index
              try await bar.settle(); ctx.capture(w, "\(tag)-25-remove-x")
              break
            }
            try await bar.closeAndWait()
            // Paste and Go: something just copied.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("https://www.theverge.com/tech", forType: .string)
            bar.system.env.copySeen = nil
            try await bar.open(); try await bar.settle(); ctx.capture(w, "\(tag)-26-paste-and-go")
            try await bar.closeAndWait()
            bar.system.env.copySeen = (NSPasteboard.general.changeCount, Date(), true)
            if let tabID = bar.system.env.context.primaryTabID {
              bar.system.env.editTabURL(tabID)
              try await ctx.waitUntil("the bar edits the address", timeout: 3) { bar.system.currentLazySearchModel != nil }
              try await bar.settle(); ctx.capture(w, "\(tag)-09-edit-address")
              try await bar.closeAndWait()
            }
          }
        }
      }

      s.test("lsclimb: results (report)", timeout: 1500, requires: ui) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let bar = try LazySearchClimbBar(ctx: ctx, window: w)
        bar.resetTimings()
        var report = LazySearchClimbReport()
        report.style = "calm"
        try await bar.open()
        report.openMs = bar.lastOpenMs
        let snapshot = try ctx.unwrap(bar.model?.snapshot, "the bar's snapshot")

        try await ctx.step("empty bar") {
          try await bar.type("")
          let rows = bar.rows()
          report.emptyBar = rows
          var seen = Set<String>()
          report.emptyBarRepeats = rows.compactMap { row in seen.insert(row.target).inserted ? nil : row.target }
        }

        try await ctx.step("sites: keys until the site is first") {
          for host in bar.topSites(25) {
            var result = LazySearchClimbReport.Query(kind: "site", query: host, expected: host)
            var typed = ""
            for character in host.prefix(10) {
              typed.append(character)
              try await bar.type(typed)
              if result.firstAfterKeys == nil, bar.rows().first?.host == host { result.firstAfterKeys = typed.count }
              if typed.count == 3 {
                result.rows = bar.rows(limit: 6)
                result.position = result.rows.firstIndex { $0.host == host }
              }
              if result.firstAfterKeys != nil, typed.count >= 3 { break }
            }
            report.queries.append(result)
          }
        }

        try await ctx.step("pages by a distinctive word of their title") {
          for (entry, word) in bar.distinctivePages(30) {
            try await bar.type(word)
            let rows = bar.rows(limit: 8)
            report.queries.append(.init(kind: "page", query: word, expected: entry.url.absoluteString, rows: rows,
                                        position: rows.firstIndex { $0.url == entry.url.absoluteString }))
          }
        }

        try await ctx.step("open pages in other workspaces, by the start of their title") {
          let pages = snapshot.tabs.filter {
            $0.workspaceID != nil && $0.workspaceID != snapshot.currentWorkspaceID && !($0.overriddenTitle ?? $0.title).isEmpty
          }
          for tab in pages.prefix(12) {
            let title = tab.overriddenTitle ?? tab.title
            let words: [String] = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { String($0) }.filter { $0.count >= 3 && !$0.allSatisfy(\.isNumber) }
            guard !words.isEmpty else { continue }
            let query = words[0..<min(2, words.count)].joined(separator: " ").lowercased()
            try await bar.type(query)
            let rows = bar.rows(limit: 8)
            report.queries.append(.init(kind: "open-page", query: query, expected: "tab:\(tab.id.uuidString)", rows: rows,
                                        position: rows.firstIndex { $0.target == "tab:\(tab.id.uuidString)" }))
          }
        }

        try await ctx.step("workspaces by the start of their name") {
          for workspace in snapshot.visibleWorkspaces {
            let letters = workspace.title.filter { $0.isLetter || $0.isNumber || $0 == " " }.trimmingCharacters(in: .whitespaces)
            guard letters.count >= 2 else { continue }
            let query = String(letters.prefix(3)).lowercased()
            try await bar.type(query)
            let rows = bar.rows(limit: 12)
            report.queries.append(.init(kind: "workspace", query: query, expected: "ws:\(workspace.id.uuidString)", rows: rows,
                                        position: rows.firstIndex { $0.target == "ws:\(workspace.id.uuidString)" }))
          }
        }

        try await ctx.step("commands") {
          let commands: [(String, String)] = [
            ("pin", "pin"), ("split", "side page"), ("settings", "settings"), ("history", "history"), ("new workspace", "new workspace"),
            ("mute", "mute"), ("find", "find"), ("copy link", "copy"), ("close", "close"), ("reload", "reload"),
            ("dark", "color scheme"), ("archive", "archive"), ("rename", "rename"), ("duplicate", "duplicate"),
          ]
          for (query, wanted) in commands {
            try await bar.type(query)
            let rows = bar.rows(limit: 8)
            report.queries.append(.init(kind: "command", query: query, expected: wanted, rows: rows,
                                        position: rows.firstIndex { $0.kind == "command" && $0.title.lowercased().contains(wanted) }))
          }
        }

        try await ctx.step("plain searches: Search comes first") {
          for query in ["weather tomorrow", "how to make sourdough", "best running shoes", "what time is it in tokyo", "translate hello to french"] {
            try await bar.type(query)
            let rows = bar.rows(limit: 4)
            report.queries.append(.init(kind: "search", query: query, expected: "search", rows: rows,
                                        position: rows.firstIndex { $0.kind == "search" }))
          }
        }

        try await ctx.step("app scopes: places found per app") {
          for app in FavoriteCatalog.all {
            let places = AppScopes.places(appID: app.id, history: snapshot.history, tabs: snapshot.tabs, limit: 500)
            guard !places.isEmpty else { continue }
            report.appPlaces[app.id] = Dictionary(grouping: places, by: \.kind).mapValues(\.count)
          }
        }

        try await ctx.step("questions: Search first, Ask Dew right under it") {
          for query in ["what does this page say about pricing", "how do i cancel my plan", "summarize the reviews here",
                        "is this open on sundays?", "compare these two laptops"] {
            try await bar.type(query)
            let rows = bar.rows(limit: 4)
            report.queries.append(.init(kind: "ask", query: query, expected: "ask", rows: rows,
                                        position: rows.firstIndex { $0.kind == "ask" }.map { $0 - 1 }))
          }
        }

        bar.close()
        report.keyMs = bar.keyMs
        report.computeMs = bar.computeMs
        report.summarize()
        ctx.log(report.summary)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Real profile data, kept on request (see the type's comment).
        ctx.attach(try encoder.encode(report), name: "lsclimb-results.json", allowedWhenPrivate: true)
      }
    }]
  }
}

/// Opens the bar and types into it one key at a time, as a person does (the field's inline completion runs).
@MainActor
final class LazySearchClimbBar {
  let ctx: E2EContext
  let window: NSWindow
  let system: CommandSystem
  private(set) var keyMs: [Double] = []
  /// The bar's own row building per key (`LazySearchModel.lastRecomputeMs`), apart from drawing and machine load.
  private(set) var computeMs: [Double] = []
  private(set) var lastOpenMs: Double = 0

  func resetTimings() { keyMs = []; computeMs = [] }

  init(ctx: E2EContext, window: NSWindow) throws {
    self.ctx = ctx
    self.window = window
    system = try ctx.unwrap(E2ECommandDriver.system, "command system")
  }

  var model: LazySearchModel? { system.currentLazySearchModel }

  /// The bar's part of the window, captured by the window server on a background thread about 60 times a second from
  /// now for `seconds` (the main thread stays free for the animation); each frame with its time in ms.
  static func recordBar(window: NSWindow, seconds: Double) -> Task<[(image: CGImage, ms: Int)], Never> {
    typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    let number = UInt32(max(0, window.windowNumber))
    let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
    let f = window.frame
    // The bar sits in the middle of the window, its top about 300 pt down, with room round it for its halo (CG space:
    // top-left origin).
    let rect = CGRect(x: f.minX + f.width * 0.2, y: screenTop - f.maxY + 240, width: f.width * 0.6, height: 340)
    return Task.detached {
      guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return [] }
      let create = unsafeBitCast(sym, to: CreateImage.self)
      var frames: [(image: CGImage, ms: Int)] = []
      let start = Date()
      while Date().timeIntervalSince(start) < seconds {
        let t = Date()
        if let image = create(rect, 1 << 3, number, 1 << 0 | 1 << 3)?.takeRetainedValue() {
          frames.append((image, Int(t.timeIntervalSince(start) * 1000)))
        }
        let spent = Date().timeIntervalSince(t)
        if spent < 1.0 / 60 { usleep(useconds_t((1.0 / 60 - spent) * 1_000_000)) }
      }
      return frames
    }
  }

  func open() async throws {
    let start = e2eNowNs()
    if model == nil { system.env.presentLazySearch() }
    try await ctx.waitUntil("Lazy Search open", timeout: 3) { self.model != nil }
    try await ctx.waitUntil("the bar's field focused", timeout: 3) {
      self.window.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
    }
    lastOpenMs = Double(e2eNowNs() - start) / 1e6
  }

  func close() {
    system.env.modals.dismiss()
  }

  func settle(_ label: String = "bar at rest") async throws {
    try await UISuites().windowAtRest(ctx, label, in: window)
  }

  /// Applies an app-level appearance and waits for the palette's system appearance input and window layers to settle.
  /// Works even when a Magic-themed page overrides `window.appearance` independently of `NSApp.appearance`.
  func setAppearance(_ look: NSAppearance.Name) async throws {
    let dark = look == .darkAqua
    NSApp.appearance = NSAppearance(named: look)
    if let app = (NSApp.delegate as? AppDelegate)?.appState {
      try await ctx.waitUntil("palette received \(dark ? "dark" : "light") appearance", timeout: 3) {
        app.palette.systemIsDark == dark
      }
    }
    try await settle("appearance settled (\(dark ? "dark" : "light"))")
  }

  func closeAndWait() async throws {
    close()
    try await ctx.waitUntil("Lazy Search closed", timeout: 3) { self.model == nil }
    try await settle("bar closed")
  }

  /// Replaces what's typed with `text`, one key at a time; records each key's time until the bar has it.
  func type(_ text: String) async throws {
    try await open()
    let model = try ctx.unwrap(self.model, "Lazy Search")
    let editor = try ctx.unwrap(window.firstResponder as? NSTextView, "the field editor")
    // Keep what's already typed when `text` continues it (the sites step types a key at a time).
    var typed = model.searchText
    if !text.lowercased().hasPrefix(typed.lowercased()) || typed.isEmpty {
      editor.selectAll(nil)
      editor.insertText("", replacementRange: editor.selectedRange())
      _ = await ctx.poll(timeout: 2, interval: 0.001) { model.searchText.isEmpty }
      typed = ""
    }
    for character in text.dropFirst(typed.count) {
      typed.append(character)
      let start = e2eNowNs()
      editor.insertText(String(character), replacementRange: editor.selectedRange())
      let target = typed.lowercased()
      if await ctx.poll(timeout: 2, interval: 0.001, { model.searchText.lowercased() == target }) {
        keyMs.append(Double(e2eNowNs() - start) / 1e6)
        computeMs.append(model.lastRecomputeMs)
      } else {
        ctx.log("the bar didn't take a key (it has \(model.searchText.count) characters)")
      }
    }
  }

  func rows(limit: Int = 30) -> [LazySearchClimbReport.Row] {
    guard let model else { return [] }
    return model.flatOptions.prefix(limit).enumerated().map { index, option in
      LazySearchClimbReport.Row(option: option, section: model.sectionTitle(ofOptionAt: index), snapshot: model.snapshot)
    }
  }

  /// Slack if the profile has places in it, else the catalog app with the most.
  static func appWithPlaces(_ snapshot: LazySearchSnapshot) -> FavoriteCatalog.App? {
    var best: (app: FavoriteCatalog.App, count: Int)?
    for app in FavoriteCatalog.all {
      let count = AppScopes.places(appID: app.id, history: snapshot.history, tabs: snapshot.tabs).count
      if app.id == "slack", count >= 3 { return app }
      if count > (best?.count ?? 2) { best = (app, count) }
    }
    return best?.app
  }

  /// The first word (5+ letters) of an open page's title in another workspace: typed, switching to that page leads.
  static func switchWord(_ snapshot: LazySearchSnapshot) -> String? {
    for tab in snapshot.tabs where tab.workspaceID != nil && tab.workspaceID != snapshot.currentWorkspaceID {
      let first = (tab.overriddenTitle ?? tab.title).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init)
      if let first, first.count >= 5, first.allSatisfy(\.isLetter) { return first.lowercased() }
    }
    return nil
  }

  /// The profile's most visited sites (history score summed per host, without "www.").
  func topSites(_ count: Int) -> [String] {
    guard let snapshot = model?.snapshot else { return [] }
    var score: [String: Double] = [:]
    for entry in snapshot.history {
      guard let host = entry.url.host?.lowercased().strip(prefix: "www."), host.contains(".") else { continue }
      score[host, default: 0] += entry.visitScore
    }
    return score.sorted { $0.value > $1.value }.prefix(count).map(\.key)
  }

  /// Well-visited pages (not a site's front page) and the rarest long word of their title.
  func distinctivePages(_ count: Int) -> [(HistoryEntry, String)] {
    guard let snapshot = model?.snapshot else { return [] }
    func words(_ title: String) -> Set<String> {
      Set(title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 5 && !$0.allSatisfy(\.isNumber) })
    }
    var frequency: [String: Int] = [:]
    for entry in snapshot.history { for word in words(entry.displayTitle) { frequency[word, default: 0] += 1 } }
    var out: [(HistoryEntry, String)] = []
    for entry in snapshot.history.sorted(by: { $0.visitScore > $1.visitScore }) {
      let path = entry.url.path
      guard !path.isEmpty, path != "/" else { continue }
      let candidates = words(entry.displayTitle).filter { (frequency[$0] ?? 0) <= 2 }
      guard let word = candidates.max(by: { ($0.count, $1) < ($1.count, $0) }) else { continue }
      out.append((entry, word))
      if out.count == count { break }
    }
    return out
  }
}

struct LazySearchClimbReport: Codable {
  struct Row: Codable {
    var section: String
    var kind: String
    var title: String
    var url: String?
    var host: String?
    /// What the row leads to: "tab:…", "ws:…", the address, "cmd:…", "search".
    var target: String

    @MainActor init(option: LazySearchOption, section: String, snapshot: LazySearchSnapshot) {
      self.section = section
      title = option.title
      var url = option.url
      switch option.action {
      case .goTo(let text):
        kind = "go-to"
        url = URL(string: text.contains("://") ? text : "https://\(text)")
        target = url?.absoluteString ?? text
      case .search: kind = "search"; target = "search"
      case .historyItem(let address, let tabID, _):
        kind = tabID == nil ? "history" : "open-page"
        url = address
        target = tabID.map { "tab:\($0.uuidString)" } ?? address.absoluteString
      case .historyVisit(let address): kind = "history"; url = address; target = address.absoluteString
      case .tab(let id, _): kind = "open-page"; url = snapshot.tabByID[id]?.url ?? url; target = "tab:\(id.uuidString)"
      case .workspace(let id): kind = "workspace"; target = "ws:\(id.uuidString)"
      case .command(let id): kind = "command"; target = "cmd:\(id.rawValue)"
      case .optionFilter: kind = "filter"; target = "filter:\(option.title)"
      case .reword: kind = "reword"; target = "reword"
      case .omnibox: kind = "extension"; target = "extension:\(option.title)"
      case .ask: kind = "ask"; target = "ask"
      case .favorite(let id): kind = "applet"; target = "tab:\(id.uuidString)"
      case .folder(let id): kind = "folder"; target = "folder:\(id.uuidString)"
      case .setUpHindsight: kind = "hindsight"; target = "hindsight"
      case .enterMode(let mode):
        kind = "mode"
        switch mode {
        case .site(let site): target = "mode:site:\(site.keyword)"
        case .filter(let filter): target = "mode:\(filter.description)"
        }
      case .settings: kind = "settings"; target = "settings"
      case .pasteAndGo: kind = "paste-and-go"; target = "paste-and-go"
      case .suggestion(let id): kind = "suggestion"; target = "suggestion:\(id)"
      case .answerAgent: kind = "answer-agent"; target = "answer-agent"
      case .stopAgent: kind = "stop-agent"; target = "stop-agent"
      case .openInApp(let place, _): kind = "app-place"; url = place; target = place.absoluteString
      case .askDew: kind = "ask"; target = "ask"
      case .askHelp: kind = "ask-help"; target = "ask-help"
      case .copyAnswer: kind = "answer"; target = "answer"
      case .setting(let key, _, _): kind = "setting"; target = "setting:\(key)"
      case .report(let code): kind = "report"; target = "report:\(code)"
      }
      self.url = url?.absoluteString
      host = url?.host?.lowercased().strip(prefix: "www.")
    }
  }

  struct Query: Codable {
    var kind: String
    var query: String
    var expected: String
    var rows: [Row] = []
    /// Where the wanted row is (0 = first, nil = not in the rows kept).
    var position: Int?
    /// Sites: keys typed before the site was the first row (nil = not within 10).
    var firstAfterKeys: Int?
  }

  struct KindSummary: Codable {
    var count = 0
    var first = 0
    var topThree = 0
    var missing = 0
    var meanKeys: Double?
  }

  var style = ""
  var openMs: Double = 0
  var keyMs: [Double] = []
  var keyMedianMs: Double = 0
  var keyP95Ms: Double = 0
  var computeMs: [Double] = []
  var computeMedianMs: Double = 0
  var computeP95Ms: Double = 0
  var emptyBar: [Row] = []
  var emptyBarRepeats: [String] = []
  var queries: [Query] = []
  /// Places found per web app in the profile's history (kind → count): how much each app's scope has to show.
  var appPlaces: [String: [String: Int]] = [:]
  var byKind: [String: KindSummary] = [:]
  var summary = ""

  mutating func summarize() {
    var kinds: [String: KindSummary] = [:]
    for query in queries {
      var k = kinds[query.kind] ?? KindSummary()
      k.count += 1
      if query.position == 0 { k.first += 1 }
      if let position = query.position, position < 3 { k.topThree += 1 }
      if query.position == nil { k.missing += 1 }
      kinds[query.kind] = k
    }
    let siteKeys = queries.filter { $0.kind == "site" }.compactMap(\.firstAfterKeys)
    if !siteKeys.isEmpty { kinds["site"]?.meanKeys = Double(siteKeys.reduce(0, +)) / Double(siteKeys.count) }
    byKind = kinds
    let sorted = keyMs.sorted()
    if !sorted.isEmpty {
      keyMedianMs = sorted[sorted.count / 2]
      keyP95Ms = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    }
    let compute = computeMs.sorted()
    if !compute.isEmpty {
      computeMedianMs = compute[compute.count / 2]
      computeP95Ms = compute[min(compute.count - 1, Int(Double(compute.count) * 0.95))]
    }
    let all = queries.count
    let first = queries.filter { $0.position == 0 }.count
    summary = "\(first)/\(all) first, open \(Int(openMs)) ms, key median \(String(format: "%.1f", keyMedianMs)) ms "
      + "(rows built in \(String(format: "%.1f", computeMedianMs)) ms, p95 \(String(format: "%.1f", computeP95Ms))), "
      + "\(emptyBarRepeats.count) repeats on the empty bar"
  }
}
