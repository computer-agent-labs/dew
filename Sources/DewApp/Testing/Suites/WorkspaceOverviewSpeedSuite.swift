#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Carbon.HIToolbox
import DewCore

/// The run loop's passes at Core Animation's commit point, from the key on.
private final class Passes { var times: [TimeInterval] = [] }

/// What one motion of the strip showed.
private struct OverviewMotion {
  var frames: [Double] = []
  var emptyMs: [Double] = []
  var seenEmpty = 0
  var built = 0
  var bodies = 0
  var hoverChanges = 0
  var onScreen: (share: Double, longestGap: Double, valid: Bool)?
  var paceOK = true
  /// The longest frame: when it ended (ms after the motion's first event), and the card fills and pointer-hold
  /// changes the state traced inside it.
  var longestAt: Double = 0
  var longestFills = 0
  var longestHolds = 0
  var fills = 0
}

/// Follows the cards entering the view during a motion: when each enters, when its first row shows on the view.
@MainActor private final class Watch {
  var entered: [UUID: CFTimeInterval] = [:]
  var shown: Set<UUID> = []
  var emptyMs: [Double] = []
  var seenEmpty = 0
}

/// The Workspaces sheet's speed beside Lazy Search's: its open and close, and scrolling the strip left and right.
///
/// One launch, one throwaway profile seeded to a large profile's size with `perf-rw-seed`'s rules (`RealWorldSuites.seedPages`):
/// 21 workspaces, 1,714 pages (the largest 300; subpages, pinned and Side pages, folders and a divider, one
/// incognito workspace; titles of real length; `perf-rw-seed`'s public addresses on about 75 hosts, never loaded, so
/// a globe until a row's site icon has been fetched; the test waits for them before the rounds and records how many
/// rows show one). Measured as the window server shows the window (`E2EScreenSampler`, captures from a
/// background thread, compared pixel by pixel), from the key's dispatch:
/// - open: ⇧⌘A → the first capture whose current card (its name and first rows, at their final place) matches how it
///   settles within 2 % of its pixels; the window's workspace first, in the middle and last in the strip;
/// - close: Esc (nothing typed) → the first capture where the sheet's middle has gone, fresh and after → walked the
///   strip to its far end;
/// - Lazy Search beside it, in the same run: Space (its own key, from the window's chrome) → its field's row as it
///   settles; Esc → gone;
/// - scrolling sideways: trackpad scrolls (Quartz phases began 1, changed 2, ended 4) at 1,000 pt/s over the whole strip
///   from a fresh showing, one pass out (cards fill as they come) and one back (all filled), alternately from the first
///   and the last workspace; extras at 4,000 pt/s, starting 50 ms after the open, reversing early, and → / ← walked and
///   held. Recorded: the main thread's frame pacing (a display link, `E2EFrameTimer`), on-screen frames over a band at
///   the cards' names (scored only where 9 in 10 captures come less than a refresh apart: `seesEveryFrame`), each
///   card's time from entering the view to its first page row being in it (on the view, not a flag), cards built,
///   card bodies evaluated and hover changes; the sidebar's page list scrolled at the same pace is the reference.
/// Rounds per case: `DEW_WSO_ROUNDS` (default 10). Run in front: `scripts/run-e2e.sh 'wso-speed'`.
final class WorkspaceOverviewSpeedSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] { [speed()] }

  /// 20 normal workspaces and one incognito (the last), 1,714 pages, the largest first.
  static let sizes = [300, 210, 170, 150, 120, 100, 90, 80, 70, 60, 55, 50, 45, 40, 35, 30, 28, 25, 22, 19, 15]
  static let rounds = Int(ProcessInfo.processInfo.environment["DEW_WSO_ROUNDS"] ?? "") ?? 10

  /// A capture matches the settled look when at most this share of its pixels differs.
  static let matches = 0.02
  /// A capture shows the sheet gone when at least this share of its pixels changed: its cards' names, rows and edges go
  /// at once, while their translucent fill gives way to the backdrop fading out (`fastSnap`), so a larger share would
  /// time the backdrop.
  static let gone = 0.05
  /// The Quartz scroll phases (`E2EInput.scroll` writes the phase into the Quartz field: began 1, changed 2, ended 4;
  /// NSEvent's .changed is 4, which Quartz reads as ended).
  static let began = NSEvent.Phase(rawValue: 1)
  static let changed = NSEvent.Phase(rawValue: 2)
  static let ended = NSEvent.Phase(rawValue: 4)

  private func speed() -> E2ESuite {
    E2ESuite("wso-speed", explicitOnly: true) { s in
      s.summary = "Workspaces sheet open / close / sideways scroll on 21 workspaces and 1,714 pages, timed on screen beside Lazy Search."
      let needs: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .foreground, .captures]
      s.test("workspaces sheet: open, close and scroll sideways on 21 workspaces / 1,714 pages, beside Lazy Search", timeout: 3600,
             requires: needs) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app state")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let env = system.env
        let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
        ctx.onCleanup { env.modals.dismiss() }
        try ctx.require(E2ECapture.isAvailable, "window captures (on-screen times)")

        // MARK: Seed
        let seeded = try await Self.seed(ctx, app)
        ctx.log("seeded: " + seeded.sizes.map(String.init).joined(separator: " "))
        ctx.metric("wso.seed.workspaces", Double(seeded.sizes.count), unit: "count")
        ctx.metric("wso.seed.pages", Double(seeded.sizes.reduce(0, +)), unit: "count")
        try ctx.require(seeded.sizes.count == 21 && seeded.sizes.reduce(0, +) == 1714, "21 workspaces, 1,714 pages",
                        "\(seeded.sizes.count) / \(seeded.sizes.reduce(0, +))")
        let strip = WorkspaceOverview.workspaces(in: app.library)
        ctx.metric("wso.strip_cards", Double(strip.count), unit: "count")
        let normal = strip.filter { !$0.isPrivate }
        let positions: [(String, Workspace)] = [("first", normal[0]), ("middle", normal[normal.count / 2]), ("last", normal[normal.count - 1])]

        // Space must reach Dew (the window's chrome has the keyboard), with single-key shortcuts on.
        let savedSettings = env.settings.settings
        if !env.settings.settings.enableSingleKeyShortcuts { env.settings.settings.enableSingleKeyShortcuts = true }
        defer { if env.settings.settings != savedSettings { env.settings.settings = savedSettings } }

        @MainActor func go(to workspace: Workspace) async {
          app.actions.goToWorkspace(workspace, userInitiated: false)
          _ = await ctx.poll(timeout: 5) { app.currentWorkspace === workspace }
          await ctx.sleep(0.6)
        }
        /// Out of every card's way (a card under the pointer is raised, and the pixels compared lean on that).
        @MainActor func parkPointer() async { await E2EInput.hover(to: NSPoint(x: 6, y: 6), in: w) }
        @MainActor func events(_ key: E2EInput.Key, modifiers: NSEvent.ModifierFlags = []) -> [NSEvent] {
          CommandTrackSuites.keyEvents(key, modifiers: modifiers, in: w)
        }
        let showAll = try ctx.unwrap(E2EInput.Key.character("a"), "the A key")
        @MainActor func openSheet() async throws {
          for event in events(showAll, modifiers: [.command, .shift]) { E2EInput.dispatch(event) }
          try await ctx.waitUntil("the Workspaces sheet opens", timeout: 5) { env.modals.modal == .workspaceOverview }
        }
        @MainActor func closeSheet() async throws {
          if env.modals.modal == .workspaceOverview {
            for event in events(.escape) { E2EInput.dispatch(event) }
            try await ctx.waitUntil("the Workspaces sheet closes", timeout: 5) { env.modals.modal == nil }
          }
          await ctx.sleep(0.4)
        }
        @MainActor func cardRect(_ id: UUID) -> NSRect? {
          E2EViewFrames.visibleFrame("workspaceOverview.card.\(id.uuidString)", in: w)
        }
        @MainActor func commitObserver(_ passes: Passes) -> CFRunLoopObserver {
          let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
          let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_001) { _, _ in
            passes.times.append(ProcessInfo.processInfo.systemUptime)
          }!
          CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
          return observer
        }
        var intervals: [Double] = []
        func noteInterval(_ samples: [E2EScreenSampler.Sample]) {
          if samples.count > 1 { intervals.append((samples.last!.time - samples.first!.time) * 1000 / Double(samples.count - 1)) }
        }
        func ms(_ from: TimeInterval, _ to: TimeInterval?) -> Double? { to.map { max(0, ($0 - from) * 1000) } }
        var failed: [String] = []

        // Each card's first page row (or nil: its pages kept back, or none), to see on the view when its pages show.
        var firstRow: [UUID: String] = [:]
        var firstPages: Set<UUID> = []
        for workspace in strip {
          if let page = WorkspaceOverview.card(for: workspace, current: workspace)?.pages.first {
            firstRow[workspace.id] = "workspaceOverview.page.\(page.id.uuidString)"
            firstPages.insert(page.id)
          }
        }
        // Only the rows read here carry a probe view, as the shipped app has none.
        WorkspaceOverviewPageRow.probedPages = firstPages
        defer { WorkspaceOverviewPageRow.probedPages = nil }
        ctx.metric("wso.probed_rows", Double(firstPages.count), unit: "count")
        let privateCards = Set(strip.filter(\.isPrivate).map(\.id))
        @MainActor func showsRows(_ id: UUID, _ state: WorkspaceOverviewState) -> Bool {
          // A card that keeps its pages back (or has none) shows its placeholder: drawn when its rows would be.
          let keptBack = privateCards.contains(id) && app.currentWorkspace?.isPrivate != true
          // Still sliding out in the opening's fan: no card draws its pages until it ends.
          if state.fanning { return false }
          guard let tag = firstRow[id], !keptBack else { return state.rowsShown.contains(id) }
          // Its first row's view is in the window, laid out: the card has its rows. (Not the row's visible part: a card
          // a point into the strip doesn't show its rows' inset yet, and read as empty for a frame or two with its rows
          // there.)
          return E2EViewFrames.frame(tag, in: w) != nil
        }

        // Every card's rows drawn once, so each row asks for its site's icon; then wait until icons stop arriving.
        do {
          await go(to: strip[0])
          try await openSheet()
          await ctx.sleep(0.5)
          for _ in 0..<(strip.count + 1) {
            for event in events(.rightArrow) { E2EInput.dispatch(event) }
            await ctx.sleep(0.25)
          }
          @MainActor func withIcons() -> Int {
            strip.reduce(0) { sum, workspace in
              sum + workspace.tabs.filter { WorkspaceOverview.lists($0) }.filter {
                FaviconLoader.shared.rowImage(engineImage: $0.liveState.faviconImage, faviconURL: $0.faviconURL, pageURL: $0.url,
                                              isPrivate: workspace.isPrivate) != nil
              }.count
            }
          }
          var last = -1, steady = 0
          for _ in 0..<30 where steady < 3 {
            await ctx.sleep(1)
            let now = withIcons()
            steady = now == last ? steady + 1 : 0
            last = now
          }
          ctx.metric("wso.seed.rows_with_an_icon", Double(last), unit: "count")
          try await closeSheet()
        }

        // MARK: Open, with the opening fan off and on (`WorkspaceOverviewFan`; on by default)
        let savedFan = UserDefaults.standard.object(forKey: WorkspaceOverviewFan.defaultsKey)
        defer { UserDefaults.standard.set(savedFan, forKey: WorkspaceOverviewFan.defaultsKey) }
        for fan in [false, true] {
        UserDefaults.standard.set(fan, forKey: WorkspaceOverviewFan.defaultsKey)
        let variant = fan ? ".fan" : ""
        for (name, workspace) in positions {
          await go(to: workspace)
          // Where its card settles, from an opening ahead of the rounds.
          await parkPointer()
          try await openSheet()
          await ctx.sleep(0.8)
          let card = try ctx.unwrap(cardRect(workspace.id), "\(name): its card in view")
          let stripRect = try ctx.unwrap(E2EViewFrames.visibleFrame("workspaceOverview.strip", in: w), "\(name): the strip")
          // `dew ui state` says where this card is and that it has its pages, for a rig outside the app (Measure).
          if let delegate = NSApp.delegate as? AppDelegate,
             let sheet = try? DewCommands(appDelegate: delegate).currentUIState().modal?.workspaces {
            let mine = sheet.cards.first(where: \.current)
            ctx.expect(mine?.pages == true && sheet.width > 0, "\(name): dew ui state has the strip and this workspace's card, drawn",
                       "\(sheet.cards.count) cards; this one \(mine.map { "\(Int($0.x)),\(Int($0.y)) \(Int($0.width))×\(Int($0.height))" } ?? "missing")")
          } else {
            failed.append("\(name): dew ui state has no Workspaces sheet")
          }
          try await closeSheet()
          // Its name and first rows: there from the first frame once the sheet opens on it.
          let region = NSRect(x: card.minX + 10, y: card.maxY - min(150, card.height - 10), width: card.width - 20, height: min(140, card.height - 20))
          var onScreen: [Double] = [], filled: [Double] = [], passCounts: [Double] = [], builds: [Double] = [], fanEnds: [Double] = []
          for round in 0..<Self.rounds {
            await parkPointer()
            await ctx.sleep(0.3)
            let passes = Passes()
            let sampler = try ctx.unwrap(E2EScreenSampler(window: w, rect: region, thumbnails: true), "sampler")
            try await ctx.firstCapture(sampler)
            let built = WorkspaceOverview.cardsBuilt
            let observer = commitObserver(passes)
            let t0 = ProcessInfo.processInfo.systemUptime
            for event in events(showAll, modifiers: [.command, .shift]) { E2EInput.dispatch(event) }
            // Every card in view has its pages, on the view.
            var allFilled: TimeInterval?
            _ = await ctx.poll(timeout: 3, interval: 0.002) {
              guard env.modals.modal == .workspaceOverview, let state = WorkspaceOverviewState.shown, state.stripFrame.width > 0 else { return false }
              let inView = state.cardsInView()
              if allFilled == nil, !inView.isEmpty, inView.allSatisfy({ showsRows($0, state) }) { allFilled = ProcessInfo.processInfo.systemUptime }
              return allFilled != nil
            }
            await ctx.sleep(0.7)
            CFRunLoopObserverInvalidate(observer)
            let samples = sampler.stop()
            noteInterval(samples)
            builds.append(Double(WorkspaceOverview.cardsBuilt - built))
            let settled = samples.last?.thumb
            if let first = samples.first(where: { $0.time >= t0 && (E2EScreenSampler.changedFraction($0.thumb, settled) ?? 1) <= Self.matches }) {
              onScreen.append(ms(t0, first.time) ?? 0)
              passCounts.append(Double(passes.times.filter { $0 >= t0 && $0 <= first.time }.count))
            } else {
              failed.append("open \(name) round \(round): no capture matched the settled card (\(samples.count) captures)")
            }
            if let value = ms(t0, allFilled) { filled.append(value) } else { failed.append("open \(name)\(variant) round \(round): cards in view never all showed their pages") }
            if fan, let end = WorkspaceOverviewState.shown?.fanEnded, let value = ms(t0, end) { fanEnds.append(value) }
            try await closeSheet()
          }
          ctx.metric("wso.open.\(name)\(variant).on_screen", samples: onScreen)
          ctx.metric("wso.open.\(name)\(variant).all_in_view_filled", samples: filled)
          ctx.metric("wso.open.\(name)\(variant).passes_to_on_screen", samples: passCounts, unit: "count")
          ctx.metric("wso.open.\(name)\(variant).cards_built", samples: builds, unit: "count")
          if fan { ctx.metric("wso.open.\(name).fan_end", samples: fanEnds) }
          // The fan is seen moving: the cards' names across the strip change over many frames as they slide out, not in
          // one or two (a slide timed from the first frame's layout reaches the screen mostly over, and seems to just
          // appear). Recorded as the window server shows it (`E2EWindowStream`): the fan is one Core Animation
          // animation, and a window capture (the sampler's) has only its end state, never the frames between. The
          // stream needs Screen Recording; without it the timings above still count, and only this goes unchecked.
          if fan && !E2EWindowStream.isAvailable {
            ctx.log("\(name): the fan's frames not recorded (no Screen Recording permission, which the window stream needs)")
          } else if fan {
            await parkPointer()
            await ctx.sleep(0.3)
            let band = NSRect(x: stripRect.minX + 20, y: stripRect.maxY - 50, width: stripRect.width - 40, height: 40)
            let stream = try await E2EWindowStream.start(w, maxFrames: 200)
            // Stopped however the test ends (a failed step mustn't leave it recording into later steps).
            ctx.onCleanup { _ = await stream.stop() }
            try await ctx.waitUntil("\(name): the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
            await ctx.sleep(0.05)
            let t0 = ProcessInfo.processInfo.systemUptime
            for event in events(showAll, modifiers: [.command, .shift]) { E2EInput.dispatch(event) }
            _ = await ctx.poll(timeout: 3) {
              guard let state = WorkspaceOverviewState.shown, (state.fanStartedAt ?? 0) >= t0 else { return false }
              return state.fanEnded != nil
            }
            await ctx.sleep(0.3)
            let frames = await stream.stop().filter { $0.contentScale == 1 }
            let shotRect = NSRect(origin: .zero, size: w.frame.size)
            let samples: [(time: TimeInterval, image: CGImage, thumb: [UInt8]?)] = frames.compactMap { f in
              guard let image = E2EScreenSampler.crop(f.image, part: band, of: shotRect) else { return nil }
              return (f.time, f.image, E2EScreenSampler.thumbnail(of: image))
            }
            let state = WorkspaceOverviewState.shown
            let started = state?.fanStartedAt.flatMap { $0 >= t0 ? $0 : nil }, ended = state?.fanEnded
            if let started, let ended {
              let during = samples.filter { $0.time >= started && $0.time <= ended + 0.02 }
              // The cards mid-slide: the recorded frame nearest the fan's middle.
              let halfway = (started + ended) / 2
              if let mid = during.min(by: { abs($0.time - halfway) < abs($1.time - halfway) }), let png = E2ECapture.pngData(mid.image) {
                ctx.attach(png, name: "wso-fan-mid-\(name).png")
              }
              let moving = zip(during.dropFirst(), during).filter { (E2EScreenSampler.changedFraction($0.thumb, $1.thumb) ?? 0) > 0.01 }.count
              ctx.metric("wso.open.\(name).fan_start", samples: [ms(t0, started) ?? 0])
              ctx.metric("wso.open.\(name).fan_frames_moving", samples: [Double(moving)], unit: "count")
              ctx.expect(moving >= 5, "\(name): the fan is seen sliding over several frames",
                         "\(moving) of \(during.count) captures changed while it ran (\(Int((ended - started) * 1000)) ms)")
            } else {
              failed.append("open \(name): the fan didn't start and end (started \(started.map { "\($0)" } ?? "never"))")
            }
            // The cards' pages glide in once they've landed, one at a time going down.
            await ctx.sleep(0.5)
            ctx.metric("wso.open.\(name).row_glides", samples: [Double(state?.rowGlides ?? 0)], unit: "count")
            ctx.expect((state?.rowGlides ?? 0) > 0, "\(name): the other cards' pages glide in", "none did")
            try await closeSheet()
            // Pictures of the motion, apart from the timed opening: their pages mid-glide, then settled (the cards
            // mid-slide are the recording's, above).
            await parkPointer()
            await ctx.sleep(0.3)
            let t1 = ProcessInfo.processInfo.systemUptime
            for event in events(showAll, modifiers: [.command, .shift]) { E2EInput.dispatch(event) }
            _ = await ctx.poll(timeout: 3) { (WorkspaceOverviewState.shown?.fanEnded ?? 0) > t1 }
            await ctx.sleep(0.1)
            _ = ctx.capture(w, "wso-glide-mid-\(name)")
            await ctx.sleep(0.6)
            _ = ctx.capture(w, "wso-settled-\(name)")
            try await closeSheet()
          }
        }
        }

        // MARK: Close (fresh, and after → walked the strip to its far end)
        let middle = positions[1].1
        await go(to: middle)
        for walked in [false, true] {
          var times: [Double] = [], firstChanges: [Double] = [], shares: [Double] = []
          for round in 0..<Self.rounds {
            await parkPointer()
            try await openSheet()
            await ctx.sleep(0.6)
            if walked {
              for _ in 0..<(strip.count + 2) {
                for event in events(.rightArrow) { E2EInput.dispatch(event) }
                await ctx.sleep(0.12)
              }
              await ctx.sleep(0.6)
            }
            // The cards' names across the strip: they go at once with the sheet (its translucent fills give way to a
            // backdrop that fades out after, which a wider region would time).
            let stripRect = try ctx.unwrap(E2EViewFrames.visibleFrame("workspaceOverview.strip", in: w), "the strip")
            let region = NSRect(x: stripRect.minX + 20, y: stripRect.maxY - 50, width: stripRect.width - 40, height: 40)
            let sampler = try ctx.unwrap(E2EScreenSampler(window: w, rect: region, thumbnails: true), "sampler")
            try await ctx.firstCapture(sampler, settle: 0.15)
            let t0 = ProcessInfo.processInfo.systemUptime
            for event in events(.escape) { E2EInput.dispatch(event) }
            _ = await ctx.poll(timeout: 3) { env.modals.modal == nil }
            await ctx.sleep(0.4)
            let samples = sampler.stop()
            noteInterval(samples)
            let before = samples.last { $0.time < t0 }?.thumb
            // The first capture that differs at all (1% of its pixels), and how much it differs.
            if let first = samples.first(where: { $0.time >= t0 && (E2EScreenSampler.changedFraction($0.thumb, before) ?? 0) >= 0.01 }) {
              firstChanges.append(ms(t0, first.time) ?? 0)
              shares.append((E2EScreenSampler.changedFraction(first.thumb, before) ?? 0) * 100)
            }
            if let gone = samples.first(where: { $0.time >= t0 && (E2EScreenSampler.changedFraction($0.thumb, before) ?? 0) >= Self.gone }) {
              times.append(ms(t0, gone.time) ?? 0)
              // Once gone it stays gone: no capture after shows the sheet again.
              let back = samples.filter { $0.time > gone.time }.first { (E2EScreenSampler.changedFraction($0.thumb, before) ?? 1) < Self.gone / 2 }
              ctx.expect(back == nil, "close \(walked ? "walked" : "fresh") round \(round): the sheet doesn't come back after it goes",
                         back.map { "it showed again \(Int(ms(gone.time, $0.time) ?? 0)) ms after it went" } ?? "")
            } else {
              failed.append("close \(walked ? "walked" : "fresh") round \(round): the sheet's middle never changed")
            }
            try await closeSheet()
          }
          ctx.metric("wso.close.\(walked ? "walked" : "fresh").on_screen", samples: times)
          ctx.metric("wso.close.\(walked ? "walked" : "fresh").first_change", samples: firstChanges)
          ctx.metric("wso.close.\(walked ? "walked" : "fresh").first_change_share", samples: shares, unit: "percent")
        }

        // MARK: Lazy Search, the reference
        do {
          await go(to: middle)
          w.makeFirstResponder(nil)
          await E2EInput.settle(0.05)
          for event in events(.space) { E2EInput.dispatch(event) }
          try await ctx.waitUntil("Lazy Search opens", timeout: 3) { CommandBarFieldRegistry.field?.window === w && c.e2eIsCommandBarOpen }
          let field = try ctx.unwrap(CommandBarFieldRegistry.field.map { $0.convert($0.bounds, to: nil) }, "its field")
          for event in events(.escape) { E2EInput.dispatch(event) }
          try await ctx.waitUntil("Lazy Search closes", timeout: 3) { !c.e2eIsCommandBarOpen }
          var opens: [Double] = [], closes: [Double] = []
          for round in 0..<Self.rounds {
            await parkPointer()
            w.makeFirstResponder(nil)
            await ctx.sleep(0.4)
            var sampler = try ctx.unwrap(E2EScreenSampler(window: w, rect: field, thumbnails: true), "sampler")
            try await ctx.firstCapture(sampler)
            var t0 = ProcessInfo.processInfo.systemUptime
            for event in events(.space) { E2EInput.dispatch(event) }
            _ = await ctx.poll(timeout: 3) { c.e2eIsCommandBarOpen }
            await ctx.sleep(0.7)
            var samples = sampler.stop()
            noteInterval(samples)
            let settled = samples.last?.thumb
            if let first = samples.first(where: { $0.time >= t0 && (E2EScreenSampler.changedFraction($0.thumb, settled) ?? 1) <= Self.matches }) {
              opens.append(ms(t0, first.time) ?? 0)
            } else {
              failed.append("Lazy Search open round \(round): no capture matched (\(samples.count) captures)")
            }
            sampler = try ctx.unwrap(E2EScreenSampler(window: w, rect: field, thumbnails: true), "sampler")
            try await ctx.firstCapture(sampler, settle: 0.15)
            t0 = ProcessInfo.processInfo.systemUptime
            for event in events(.escape) { E2EInput.dispatch(event) }
            _ = await ctx.poll(timeout: 3) { !c.e2eIsCommandBarOpen }
            await ctx.sleep(0.4)
            samples = sampler.stop()
            noteInterval(samples)
            let before = samples.last { $0.time < t0 }?.thumb
            if let gone = samples.first(where: { $0.time >= t0 && (E2EScreenSampler.changedFraction($0.thumb, before) ?? 0) >= Self.gone }) {
              closes.append(ms(t0, gone.time) ?? 0)
            } else {
              failed.append("Lazy Search close round \(round): its field never went")
            }
            if c.e2eIsCommandBarOpen {
              for event in events(.escape) { E2EInput.dispatch(event) }
              _ = await ctx.poll(timeout: 2) { !c.e2eIsCommandBarOpen }
            }
          }
          ctx.metric("ls.open.on_screen", samples: opens)
          ctx.metric("ls.close.on_screen", samples: closes)
        }

        // MARK: Scrolling sideways
        let timer = E2EFrameTimer()
        let content = try ctx.unwrap(w.contentView, "content view")
        let pitch = Double(WorkspaceOverviewLayout.cardWidth + WorkspaceOverviewLayout.cardSpacing)
        let stripLength = Double(strip.count) * pitch + 300

        /// Scrolls the strip by `distance` points (positive: toward its end) at `pace` pt/s with trackpad phases,
        /// watching the cards and the frames; `band` is the strip's band at the cards' names (window coordinates).
        @MainActor func scroll(_ distance: Double, pace: Double, sign: Double, at point: NSPoint, band: NSRect,
                               state: WorkspaceOverviewState, position: @MainActor () -> Double?) async -> OverviewMotion {
          var motion = OverviewMotion()
          let watch = Watch()
          for id in state.cardsInView() where showsRows(id, state) { watch.shown.insert(id) }
          timer.onTick = { now in
            for id in state.cardsInView() where !watch.shown.contains(id) {
              if watch.entered[id] == nil { watch.entered[id] = now }
              if showsRows(id, state) {
                watch.shown.insert(id)
                let waited = (now - watch.entered[id]!) * 1000
                watch.emptyMs.append(waited)
                if waited > 0 { watch.seenEmpty += 1 }
              }
            }
          }
          let sampler = E2EScreenSampler(window: w, rect: band, thumbnails: true)
          timer.start(on: content, capacity: 4096)
          WorkspaceOverviewState.trace = []
          let built = WorkspaceOverview.cardsBuilt, bodies = WorkspaceOverviewCardView.bodies, hovers = state.hoverChanges
          let startOffset = position()
          let duration = abs(distance) / pace
          let steps = max(2, Int(duration * 120))
          let per = CGFloat(distance * sign) / CGFloat(steps)
          let from = CACurrentMediaTime(), t0 = E2EInput.now
          for step in 1...steps {
            E2EInput.scroll(dx: per, dy: 0, at: point, in: w, phase: step == 1 ? Self.began : Self.changed)
            let wait = t0 + Double(step) / 120 - E2EInput.now
            if wait > 0 { await E2EInput.settle(wait) } else { await Task.yield() }
          }
          E2EInput.scroll(dx: 0, dy: 0, at: point, in: w, phase: Self.ended)
          let drove = E2EInput.now - t0
          await ctx.sleep(0.6)
          let to = CACurrentMediaTime()
          timer.stop()
          timer.onTick = nil
          let samples = sampler?.stop() ?? []
          noteInterval(samples)
          motion.frames = timer.intervals(from: from, to: to)
          let trace = WorkspaceOverviewState.trace ?? []
          WorkspaceOverviewState.trace = nil
          motion.fills = trace.filter { $0.event == "fill" }.count
          if let longest = timer.endTimes.indices.filter({ timer.endTimes[$0] > from && timer.endTimes[$0] <= to })
            .max(by: { timer.intervalsMs[$0] < timer.intervalsMs[$1] }) {
            let end = timer.endTimes[longest], start = end - timer.intervalsMs[longest] / 1000
            let inside = trace.filter { $0.at >= start && $0.at < end }
            motion.longestAt = (end - from) * 1000
            motion.longestFills = inside.filter { $0.event == "fill" }.count
            motion.longestHolds = inside.filter { $0.event != "fill" }.count
          }
          motion.emptyMs = watch.emptyMs
          motion.seenEmpty = watch.seenEmpty + watch.entered.keys.filter { !watch.shown.contains($0) }.count
          motion.built = WorkspaceOverview.cardsBuilt - built
          motion.bodies = WorkspaceOverviewCardView.bodies - bodies
          motion.hoverChanges = state.hoverChanges - hovers
          // The pace held (the driver runs on the main thread: a stall delays it), and the strip moved.
          var moved = 0.0
          if let a = startOffset, let b = position() { moved = abs(b - a) }
          motion.paceOK = drove <= duration * 1.1 + 0.05 && moved > 0
          // On screen, while it moved: a new frame is a capture that differs from the one before it.
          let refresh = timer.refreshMs / 1000
          let moving = samples.filter { $0.time >= t0 && $0.time <= t0 + drove }
          if moving.count > 2 {
            var changes: [TimeInterval] = []
            for (a, b) in zip(moving, moving.dropFirst()) where (E2EScreenSampler.changedFraction(a.thumb, b.thumb, threshold: 3) ?? 0) > 0 {
              changes.append(b.time)
            }
            let gaps = zip(changes, changes.dropFirst()).map { ($1 - $0) * 1000 }
            let slots = max(1, (moving.last!.time - moving.first!.time) / refresh)
            motion.onScreen = (Double(changes.count) / slots, gaps.max() ?? 0, Self.seesEveryFrame(moving, refresh: refresh))
          }
          return motion
        }
        @MainActor func record(_ name: String, _ motions: [OverviewMotion]) {
          let frames = motions.flatMap(\.frames)
          ctx.metric("\(name).frame_ms", samples: frames, keepSamples: false)
          ctx.metric("\(name).longest_frame_ms", samples: motions.map { $0.frames.max() ?? 0 })
          ctx.metric("\(name).hitch_ratio", frames.isEmpty ? 0 : Double(frames.filter { $0 > timer.refreshMs * 1.5 }.count) / Double(frames.count), unit: "ratio")
          ctx.metric("\(name).card_empty_ms", samples: motions.flatMap(\.emptyMs))
          ctx.metric("\(name).cards_seen_empty", Double(motions.reduce(0) { $0 + $1.seenEmpty }), unit: "count")
          ctx.metric("\(name).cards_built", samples: motions.map { Double($0.built) }, unit: "count")
          ctx.metric("\(name).card_bodies", samples: motions.map { Double($0.bodies) }, unit: "count")
          ctx.metric("\(name).hover_changes", samples: motions.map { Double($0.hoverChanges) }, unit: "count")
          ctx.metric("\(name).fills", samples: motions.map { Double($0.fills) }, unit: "count")
          ctx.metric("\(name).longest_frame_at_ms", samples: motions.map(\.longestAt))
          ctx.metric("\(name).longest_frame_fills", samples: motions.map { Double($0.longestFills) }, unit: "count")
          ctx.metric("\(name).longest_frame_holds", samples: motions.map { Double($0.longestHolds) }, unit: "count")
          let valid = motions.compactMap { $0.onScreen }.filter { $0.valid }
          if valid.isEmpty {
            ctx.log("\(name): on-screen frames below the rig's floor (1 in 10 captures or more came a refresh or longer apart)")
          } else {
            ctx.metric("\(name).on_screen_new_frame_share", samples: valid.map { $0.share }, unit: "ratio")
            ctx.metric("\(name).on_screen_longest_gap_ms", samples: valid.map { $0.longestGap })
          }
          let rejected = motions.filter { !$0.paceOK }.count
          if rejected > 0 { ctx.log("\(name): \(rejected) of \(motions.count) motions missed their pace or didn't move the strip") }
          ctx.metric("\(name).rejected", Double(rejected), unit: "count")
        }

        /// A fresh showing on `start`, the pointer resting on a card at mid-height.
        @MainActor func freshSheet(on start: Workspace) async throws -> (state: WorkspaceOverviewState, point: NSPoint, band: NSRect) {
          await go(to: start)
          await parkPointer()
          try await openSheet()
          await ctx.sleep(0.8)
          let stripRect = try ctx.unwrap(E2EViewFrames.visibleFrame("workspaceOverview.strip", in: w), "the strip")
          let point = NSPoint(x: stripRect.midX, y: stripRect.midY)
          await E2EInput.hover(to: point, in: w)
          await ctx.sleep(0.3)
          let band = NSRect(x: stripRect.minX, y: stripRect.maxY - 50, width: stripRect.width, height: 40)
          return (try ctx.unwrap(WorkspaceOverviewState.shown, "the sheet's state"), point, band)
        }
        /// The strip's offset: how far its first card's frame has moved left of where it starts.
        @MainActor func offset(_ state: WorkspaceOverviewState) -> Double? {
          state.cardFrames[strip[0].id].map { -Double($0.minX - state.stripFrame.minX) }
        }

        // Which sign scrolls toward the strip's end: proved on a fresh showing in the middle (at an end one way is
        // clamped), and that the events move it at all.
        var sign = 1.0
        do {
          let (state, point, _) = try await freshSheet(on: middle)
          let before = offset(state) ?? 0
          E2EInput.scroll(dx: 0, dy: 0, at: point, in: w, phase: Self.began)
          for _ in 0..<10 {
            E2EInput.scroll(dx: 20, dy: 0, at: point, in: w, phase: Self.changed)
            await ctx.sleep(0.012)
          }
          E2EInput.scroll(dx: 0, dy: 0, at: point, in: w, phase: Self.ended)
          await ctx.sleep(0.5)
          let after = offset(state) ?? 0
          try ctx.require(abs(after - before) > 20, "posted trackpad scrolls move the strip", "offset \(before) → \(after)")
          sign = after > before ? 1 : -1
          try await closeSheet()
        }

        // A round that misses its path or pace is re-run, never for its frame intervals; it stays in the result as
        // rejected; over 1 in 5 rejected: the case is unscorable.
        var out: [OverviewMotion] = [], back: [OverviewMotion] = [], rejectedOut: [OverviewMotion] = [], rejectedBack: [OverviewMotion] = []
        var round = 0
        while out.count < Self.rounds, round < Self.rounds * 2 {
          let fromStart = round % 2 == 0
          round += 1
          // The last normal workspace (an incognito one opens in a window of its own).
          let (state, point, band) = try await freshSheet(on: fromStart ? normal[0] : normal[normal.count - 1])
          let first = await scroll(fromStart ? stripLength : -stripLength, pace: 1000, sign: sign, at: point, band: band, state: state) { offset(state) }
          let second = await scroll(fromStart ? -stripLength : stripLength, pace: 1000, sign: sign, at: point, band: band, state: state) { offset(state) }
          try await closeSheet()
          if first.paceOK && second.paceOK {
            out.append(first)
            back.append(second)
          } else {
            rejectedOut.append(first)
            rejectedBack.append(second)
            ctx.log("scroll round \(round) rejected: pace or path missed (out \(first.paceOK), back \(second.paceOK)); longest frames \(first.frames.max() ?? 0) / \(second.frames.max() ?? 0) ms")
          }
        }
        record("wso.scroll.first_pass", out)
        record("wso.scroll.return_pass", back)

        // Where the main thread's time goes while the strip moves (unscored: the sampler's stops slow it a little):
        // a first pass and a return pass, profiles in the artifacts.
        do {
          let (state, point, band) = try await freshSheet(on: normal[0])
          for (name, distance) in [("first", stripLength), ("return", -stripLength)] {
            let sampler = MainThreadSampler()
            sampler.start()
            _ = await scroll(distance, pace: 1000, sign: sign, at: point, band: band, state: state) { offset(state) }
            sampler.stop()
            try sampler.report().write(to: ctx.artifactDirectory.appendingPathComponent("profile-scroll-\(name).json"))
            ctx.log("profile scroll \(name): \(sampler.samples) main-thread samples")
          }
          try await closeSheet()
          // And five openings and closings.
          await go(to: middle)
          let sampler = MainThreadSampler()
          sampler.start()
          for _ in 0..<5 {
            try await openSheet()
            await ctx.sleep(0.6)
            try await closeSheet()
          }
          sampler.stop()
          try sampler.report().write(to: ctx.artifactDirectory.appendingPathComponent("profile-open-close.json"))
        }
        if !rejectedOut.isEmpty { record("wso.scroll.rejected_first_pass", rejectedOut); record("wso.scroll.rejected_return_pass", rejectedBack) }
        let scorable = rejectedOut.count * 5 <= out.count + rejectedOut.count
        ctx.metric("wso.scroll.scorable", scorable ? 1 : 0, unit: "bool")
        if !scorable { ctx.log("wso.scroll: unscorable (\(rejectedOut.count) of \(out.count + rejectedOut.count) rounds rejected)") }

        // Extras, three rounds each: a fling; a scroll 50 ms after the open; a reversal before the cards ahead filled.
        var fling: [OverviewMotion] = [], early: [OverviewMotion] = [], reversal: [OverviewMotion] = []
        for _ in 0..<3 {
          var (state, point, band) = try await freshSheet(on: normal[0])
          fling.append(await scroll(stripLength, pace: 4000, sign: sign, at: point, band: band, state: state) { offset(state) })
          try await closeSheet()

          // Opened again, the strip where the last showing had it (pointer and band as there), scrolled 50 ms after the key.
          await go(to: middle)
          try await openSheet()
          await ctx.sleep(0.05)
          state = try ctx.unwrap(WorkspaceOverviewState.shown, "the sheet's state")
          early.append(await scroll(stripLength / 2, pace: 1000, sign: sign, at: point, band: band, state: state) { offset(state) })
          try await closeSheet()

          (state, point, band) = try await freshSheet(on: middle)
          reversal.append(await scroll(1500, pace: 2000, sign: sign, at: point, band: band, state: state) { offset(state) })
          reversal.append(await scroll(-3000, pace: 2000, sign: sign, at: point, band: band, state: state) { offset(state) })
          try await closeSheet()
        }
        record("wso.scroll.fling", fling)
        record("wso.scroll.early", early)
        record("wso.scroll.reversal", reversal)

        // The keys after fresh openings: → to the far end and ← back, settled (0.2 s a press) and held (key repeat).
        for (name, gap) in [("settled", 0.2), ("held", 0.033)] {
          var frames: [Double] = []
          var seenEmpty = 0
          for _ in 0..<3 {
            let (state, _, _) = try await freshSheet(on: normal[0])
            await parkPointer()
            let watch = Watch()
            for id in state.cardsInView() where showsRows(id, state) { watch.shown.insert(id) }
            timer.onTick = { now in
              for id in state.cardsInView() where !watch.shown.contains(id) {
                if watch.entered[id] == nil { watch.entered[id] = now }
                if showsRows(id, state) {
                  watch.shown.insert(id)
                  if now > watch.entered[id]! { watch.seenEmpty += 1 }
                }
              }
            }
            timer.start(on: content, capacity: 4096)
            let from = CACurrentMediaTime()
            for key in [E2EInput.Key.rightArrow, .leftArrow] {
              for _ in 0..<(strip.count + 1) {
                for event in events(key) { E2EInput.dispatch(event) }
                await ctx.sleep(gap)
              }
            }
            await ctx.sleep(0.5)
            frames += timer.intervals(from: from, to: CACurrentMediaTime())
            timer.stop()
            timer.onTick = nil
            seenEmpty += watch.seenEmpty + watch.entered.keys.filter { !watch.shown.contains($0) }.count
            try await closeSheet()
          }
          ctx.metric("wso.keys.\(name).frame_ms", samples: frames, keepSamples: false)
          ctx.metric("wso.keys.\(name).hitch_ratio", frames.isEmpty ? 0 : Double(frames.filter { $0 > timer.refreshMs * 1.5 }.count) / Double(frames.count), unit: "ratio")
          ctx.metric("wso.keys.\(name).cards_seen_empty", Double(seenEmpty), unit: "count")
        }
        ctx.metric("wso.refresh_ms", timer.refreshMs)

        // MARK: The sidebar's page list scrolled at the same pace: the reference
        do {
          let largest = try ctx.unwrap(app.library.workspaces.first { $0.tabs.count >= Self.sizes[0] }, "the largest workspace")
          await go(to: largest)
          let scrollView = try ctx.unwrap(d.e2eSidebarScrollView(), "sidebar scroll view")
          let at = scrollView.convert(NSPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: nil)
          let band = NSRect(x: at.x - 100, y: at.y - 20, width: 200, height: 40)
          var motions: [OverviewMotion] = []
          for _ in 0..<Self.rounds {
            var motion = OverviewMotion()
            let sampler = E2EScreenSampler(window: w, rect: band, thumbnails: true)
            timer.start(on: content, capacity: 4096)
            let from = CACurrentMediaTime(), t0 = E2EInput.now
            await E2EInput.smoothScroll(dy: -3000, at: at, in: w, duration: 3)
            let drove = E2EInput.now - t0
            await E2EInput.smoothScroll(dy: 3000, at: at, in: w, duration: 3)
            await ctx.sleep(0.3)
            motion.frames = timer.intervals(from: from, to: CACurrentMediaTime())
            timer.stop()
            let samples = sampler?.stop() ?? []
            let refresh = timer.refreshMs / 1000
            let moving = samples.filter { $0.time >= t0 && $0.time <= t0 + drove }
            if moving.count > 2 {
              var changes: [TimeInterval] = []
              for (a, b) in zip(moving, moving.dropFirst()) where (E2EScreenSampler.changedFraction(a.thumb, b.thumb, threshold: 3) ?? 0) > 0 {
                changes.append(b.time)
              }
              let gaps = zip(changes, changes.dropFirst()).map { ($1 - $0) * 1000 }
              motion.onScreen = (Double(changes.count) / max(1, (moving.last!.time - moving.first!.time) / refresh), gaps.max() ?? 0, Self.seesEveryFrame(moving, refresh: refresh))
            }
            motions.append(motion)
          }
          record("sidebar.scroll", motions)
        }

        ctx.metric("wso.capture_interval_ms", samples: intervals, keepSamples: false)
        ctx.expect(failed.isEmpty, "every round measured", failed.prefix(12).joined(separator: " | "))
      }
    }
  }

  /// Whether captures this close together score the on-screen frames: every displayed frame must be seen by at least one
  /// capture, so 9 in 10 of them come less than a refresh apart (the sampler on its own connection: about one every 10–11 ms).
  static func seesEveryFrame(_ samples: [E2EScreenSampler.Sample], refresh: TimeInterval) -> Bool {
    let spacing = zip(samples.dropFirst(), samples).map { $0.time - $1.time }.sorted()
    guard !spacing.isEmpty else { return false }
    return spacing[min(spacing.count - 1, spacing.count * 9 / 10)] < refresh
  }

  /// 21 workspaces in `sizes` with `perf-rw-seed`'s rules (`RealWorldSuites.seedPages`): the last one incognito; in the
  /// workspaces of 40 pages or more two folders of 8 Main pages each, the first with a divider over 4 of them. Each
  /// remembers a page. Returns the pages each got.
  @MainActor static func seed(_ ctx: E2EContext, _ app: AppState) async throws -> (sizes: [Int], ids: [UUID]) {
    let sites = ["Pull request #4821 · Refactor the sidebar's drag controller", "Inbox (3) — ada@example.com",
                 "Q4 planning — shared notes and decisions", "How to cook risotto: a step-by-step guide",
                 "Flight to Lisbon, Fri 21 Nov · Booking reference", "Design review: Workspaces sheet, round 3",
                 "Weekly metrics dashboard · Retention by cohort", "Issue 1182: Crash when closing a mini-window",
                 "The 25 best documentaries of the decade", "Calendar · Week of 17 November",
                 "Spreadsheet: Budget 2027 (draft)", "Forum: Anyone else seeing slow Wi-Fi on macOS?"]
    var counts = RealWorldSuites.SeedCounts()
    var siteIndex = 0
    var sizes: [Int] = [], ids: [UUID] = []
    for (index, size) in Self.sizes.enumerated() {
      let incognito = index == Self.sizes.count - 1
      let workspace = app.actions.createWorkspace(title: incognito ? "WSO Private" : String(format: "WSO %02d", index + 1),
                                                  icon: ["star", "folder", "briefcase", "book", "globe"][index % 5],
                                                  isPrivate: incognito, goTo: false)
      let before = counts.tabs
      // `perf-rw-seed`'s sites in turn (about 75 hosts, never loaded here: each row's icon is its site's).
      let remembered = RealWorldSuites.seedPages(app, in: workspace, size: size, counts: &counts) { i in
        let base = RealWorldSuites.scaleSites[siteIndex % RealWorldSuites.scaleSites.count]
        siteIndex += 1
        let url = URL(string: base.contains("#") || base.contains("?") ? base : "\(base)?ref=wso\(siteIndex)")!
        return (url, sites[(index * 7 + i) % sites.count])
      }
      sizes.append(counts.tabs - before)
      ids.append(workspace.id)
      if size >= 40 {
        let main = workspace.tabs.filter { $0.parent == nil && !$0.pinned && !$0.displayInSideView }
        for (f, name) in ["Reading", "Projects"].enumerated() {
          let pages = Array(main.dropFirst(4 + f * 8).prefix(8))
          guard pages.count == 8, let folder = app.actions.createFolder(in: workspace, name: name) else { continue }
          app.actions.move(pages, into: folder)
          if f == 0 { app.actions.createDivider(with: Array(pages.suffix(4)), in: folder) }
        }
      }
      if let remembered {
        app.actions.goToWorkspace(workspace, userInitiated: false)
        app.actions.goToTab(remembered, userInitiated: false)
      }
    }
    await ctx.sleep(1)
    return (sizes, ids)
  }
}
