#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Where a workspace switch spends the main thread during swipes, before
/// any of it is staged behind a swipe chain. Explicit only; run on a real-profile snapshot (`--profile`), Debug and
/// Release. Per case: frame pacing, main-thread stalls and CPU, and `SwitchCost` per part (count, total, worst).
final class WorkspaceSwipePerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-workspace-swipe", explicitOnly: true) { s in
      s.test("swipe chains: quick 3-swipe chains and single swipes, pages not yet loaded and loaded", timeout: 420,
             requires: [.shellDriver, .foreground, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        try workspaceRowOn(ctx, app)
        let row = try ctx.unwrap(app.workspaceRow, "row controller")
        if row.startStallLog() { ctx.onCleanup { row.stopStallLog() } }
        // Fewer than 6 workspaces (a test Mac's demo profile, not a real-profile snapshot): seeded with fixture pages, so
        // main and a change compare on one host. Absolute numbers then aren't a real profile's.
        let have = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace).count
        if have < 6 {
          let url = try ctx.fixture("/theme/none.html")
          for k in 0..<(6 - have) {
            _ = try await ctx.workspace(d, "Swipe perf \(k)", tree: (0..<3).map { ("perf page \(k).\($0)", []) },
                                        urls: Array(repeating: url, count: 3))
          }
          ctx.log("seeded \(6 - have) workspaces of 3 fixture pages (had \(have))")
        }
        let list = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace)
        guard list.count >= 6 else { try ctx.skip("needs 6 workspaces in this window (has \(list.count))") }
        #if DEBUG
        ctx.log("build: Debug")
        #else
        ctx.log("build: Release")
        #endif
        ctx.metric("swipeperf.workspaces", Double(list.count), unit: "count")
        ctx.metric("swipeperf.pages", Double(list.reduce(0) { $0 + $1.tabs.count }), unit: "count")
        // Room for a 3-chain on, then single swipes into workspaces not visited yet.
        let i0 = max(0, min(list.firstIndex { $0 === app.currentWorkspace } ?? 0, list.count - 6))
        await d.e2eSelectWorkspace(id: list[i0].id.uuidString)
        try await ctx.waitUntil("start workspace", timeout: 5) { app.currentWorkspace === list[i0] }
        await E2EInput.hover(to: NSPoint(x: (w.contentView?.bounds.maxX ?? 800) - 60, y: (w.contentView?.bounds.midY ?? 400)), in: w)
        await ctx.sleep(3)

        let timer = E2EPhaseFrameTimer()
        timer.start(on: try ctx.unwrap(w.contentView, "content"))
        defer { timer.stop() }

        /// Each completed swipe's longest gap between the swipe view's frames, from its start through the hand-off.
        var swipeGaps: [Double] = []

        /// One swipe as fingers make it: ~200 ms of movement, then the lift past halfway (the spring takes it on). A
        /// chained one is left settling (the next swipe catches it on its way, which switches there); the last of a
        /// chain, or a single one, completes at once.
        @MainActor func swipe(_ direction: CGFloat, completes: Bool) async throws {
          let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe token")
          for step in 1...12 {
            row.debugSwipe(token, amount: direction * 0.05 * CGFloat(step))
            await ctx.sleep(0.016)
          }
          row.debugSwipe(token, amount: direction * 0.6, ended: true)
          await ctx.sleep(0.032)
          guard completes else { return }
          await ctx.sleep(0.016)
          row.debugSwipe(token, amount: direction, complete: true)
          try await ctx.waitUntil("swipe handed off", timeout: 5) { !row.swipe.isActive && row.swipe.view?.isCovered != true }
          swipeGaps.append((row.swipe.view?.maxFrameGap ?? 0) * 1000)
        }

        @MainActor func runCase(_ name: String, _ body: () async throws -> Void) async throws {
          SwitchCost.reset()
          row.stalls = []
          swipeGaps = []
          let cpu0 = E2EPhaseFrameTimer.mainThreadCPUms()
          let root0 = SidebarCellCounters.rootLayoutMs
          let started = CACurrentMediaTime()
          timer.phase = name
          try await body()
          // What the last landing set off afterwards (a page created a turn later, focused in its refresh).
          await ctx.sleep(0.8)
          timer.phase = "idle"
          let seconds = CACurrentMediaTime() - started
          let frames = timer.samples.filter { $0.phase == name }.map(\.ms)
          ctx.metric("swipeperf.\(name).frame_ms", samples: frames, keepSamples: false)
          ctx.metric("swipeperf.\(name).swipe_gap_ms", samples: swipeGaps, keepSamples: false)
          ctx.metric("swipeperf.\(name).frames_over_25ms", Double(frames.filter { $0 > 25 }.count), unit: "count")
          ctx.metric("swipeperf.\(name).stalls_over_50ms", Double(row.stalls.count), unit: "count")
          ctx.metric("swipeperf.\(name).stall_max", (row.stalls.max() ?? 0) * 1000)
          ctx.metric("swipeperf.\(name).main_cpu_ms_per_s", (E2EPhaseFrameTimer.mainThreadCPUms() - cpu0) / seconds)
          ctx.metric("swipeperf.\(name).root_layout_ms", SidebarCellCounters.rootLayoutMs - root0)
          let switches = max(1, SwitchCost.stats["switch"]?.count ?? 0)
          for (part, stat) in SwitchCost.stats.sorted(by: { $0.value.ms > $1.value.ms }) {
            ctx.log("\(name) \(part): n=\(stat.count) total=\(Int(stat.ms)) ms per-switch=\(String(format: "%.1f", stat.ms / Double(switches))) ms worst=\(String(format: "%.1f", stat.max)) ms")
            if stat.ms > 0 {
              ctx.metric("swipeperf.\(name).\(part).ms_per_switch", stat.ms / Double(switches))
              ctx.metric("swipeperf.\(name).\(part).worst", stat.max)
            }
            ctx.metric("swipeperf.\(name).\(part).count", Double(stat.count), unit: "count")
          }
        }

        // 1. A quick chain of three into workspaces whose pages aren't loaded yet; then the same three, loaded.
        try await runCase("chain_cold") {
          try await swipe(-1, completes: false); try await swipe(-1, completes: false); try await swipe(-1, completes: true)
        }
        try await ctx.waitUntil("chain on", timeout: 3) { app.currentWorkspace === list[i0 + 3] }
        await ctx.sleep(2)
        // A CPU sample of the warm chains (what the main thread does after a switch, beyond the timed parts).
        let samplePath = NSTemporaryDirectory() + "swipeperf-sample-\(ProcessInfo.processInfo.processIdentifier).txt"
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "12", "1", "-mayDie", "-file", samplePath]
        sampler.standardOutput = FileHandle.nullDevice
        sampler.standardError = FileHandle.nullDevice
        do { try sampler.run(); ctx.log("sampling to \(samplePath)") } catch { ctx.log("sample failed: \(error)") }
        try await runCase("chain_warm") {
          for k in 0..<10 {
            let direction: CGFloat = k % 2 == 0 ? 1 : -1
            try await swipe(direction, completes: false); try await swipe(direction, completes: false)
            try await swipe(direction, completes: true)
            await ctx.sleep(0.5)
          }
        }
        // 2. Single swipes between loaded workspaces, then single swipes on into ones not loaded yet.
        await ctx.sleep(1)
        try await runCase("single_warm") {
          for k in 0..<10 {
            try await swipe(k % 2 == 0 ? 1 : -1, completes: true)
            await ctx.sleep(0.5)
          }
        }
        try await runCase("single_cold") {
          let index = list.firstIndex { $0 === app.currentWorkspace } ?? i0
          for _ in 0..<max(0, min(2, list.count - 1 - index)) {
            try await swipe(-1, completes: true)
            await ctx.sleep(0.5)
          }
        }
        ctx.log("visited: \(list.firstIndex { $0 === app.currentWorkspace } ?? -1) of \(list.count)")

        // 3. Across light and dark: Magic on a light Mac, a dark page's workspace, a light one's and a dark one's again
        //    (each switch changes the window's light or dark). Single swipes back and forth, then chains of two.
        let (scheme, appearance) = (app.colorScheme, NSApp.appearance)
        ctx.onCleanup {
          NSApp.appearance = appearance
          app.colorScheme = scheme
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        app.colorScheme = .magic
        var crossing: [Workspace] = []
        for (k, page) in ["/theme/night.html", "/theme/cream.html", "/theme/night.html"].enumerated() {
          let tree = try await ctx.workspace(d, "Swipe perf cross \(k)", tree: [("cross page \(k)", [])], urls: [try ctx.fixture(page)])
          // Shown once, so it tells its colors (a page out of sight tells none).
          await d.e2eSelectWorkspace(id: tree.ws)
          let tab = try ctx.unwrap(UUID(uuidString: tree.order[0]).flatMap(app.findTab), "cross page \(k)")
          app.actions.goToTab(tab)
          try await ctx.waitUntil("cross page \(k) told its colors", timeout: 10) { tab.liveState.themeColor != nil }
          crossing.append(try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: tree.ws)!), "cross workspace \(k)"))
        }
        await d.e2eSelectWorkspace(id: crossing[0].id.uuidString)
        try await ctx.waitUntil("on the first dark one", timeout: 5) { app.currentWorkspace === crossing[0] }
        await ctx.sleep(2)
        try await runCase("cross_single") {
          for k in 0..<10 {
            try await swipe(k % 2 == 0 ? -1 : 1, completes: true)
            await ctx.sleep(0.5)
          }
        }
        try await runCase("cross_chain") {
          for k in 0..<4 {
            let direction: CGFloat = k % 2 == 0 ? -1 : 1
            try await swipe(direction, completes: false); try await swipe(direction, completes: true)
            await ctx.sleep(0.5)
          }
        }
      }
    }]
  }
}
