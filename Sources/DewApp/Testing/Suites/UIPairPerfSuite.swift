#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

/// Sidebar timing for paired pages (explicit only; the before and after of `Workspace.attachedMainIDs`). In a 120-page
/// workspace: a page added and removed (as ⌘T's New Page comes and goes), a page paired with a main page and separated
/// again, and a side page that names its main page before it's in the list (as a load or a sync brings it), added and
/// removed. For each: the call's own time, the main thread's CPU over the next 350 ms (the rows drawn again), and the
/// sidebar rows laid out; medians of 15, after one round to warm up, with the same window of doing nothing as a baseline.
/// One measured call (`UIPairPerfSuites`).
private struct PairTimingSample { var call: Double; var cpu: Double; var rows: Double }

final class UIPairPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiperf-pairs", explicitOnly: true) { s in
      s.summary = "Paired pages: a page added and removed, paired and separated, and named before its main page (timings)."
      s.test("pairs: a page added and removed, paired and separated, and named before its main page, in a 120-page workspace",
             timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
        let (d, _) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let names = (0..<120).map { "p\($0)" } + (0..<2).map { "s\($0)" }
        let t = try await ctx.workspace(d, "Pair timing", tree: names.map { ($0, []) })
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
        let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
        let pages = try names.map { n in try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t.byName[n] }, n) }
        let mains = Array(pages.prefix(120)), sides = Array(pages.suffix(2))
        for side in sides { side.displayInSideView = true }
        await d.e2eSelectTab(id: mains[0].id.uuidString)
        await ctx.sleep(1.0)

        var samples: [String: [PairTimingSample]] = [:]
        @MainActor func measure(_ name: String, keep: Bool, _ op: () -> Void) async {
          let rows = SidebarCellCounters.layouts, cpu = E2EPhaseFrameTimer.mainThreadCPUms(), start = CACurrentMediaTime()
          op()
          let call = (CACurrentMediaTime() - start) * 1000
          await ctx.sleep(0.35)
          if keep {
            samples[name, default: []].append(PairTimingSample(call: call, cpu: E2EPhaseFrameTimer.mainThreadCPUms() - cpu,
                                                     rows: Double(SidebarCellCounters.layouts - rows)))
          }
        }
        let pairedMain = mains[60], namedMain = mains[30]
        for round in 0..<16 {
          let keep = round > 0
          await measure("idle", keep: keep) {}
          let fresh = BrowserTab(url: URL(string: "about:blank"), title: "Fresh")
          await measure("add", keep: keep) { ws.addToTabs(fresh) }
          await measure("remove", keep: keep) { ws.removeFromTabs(fresh) }
          await measure("pair", keep: keep) { _ = app.actions.attach(sides[0], to: pairedMain) }
          try ctx.require(ws.attachedSide(of: pairedMain) === sides[0], "round \(round): paired")
          await measure("separate", keep: keep) { _ = app.actions.detach(sides[0]) }
          try ctx.require(ws.attachedSide(of: pairedMain) == nil, "round \(round): separated")
          let early = BrowserTab(url: URL(string: "about:blank"), title: "Early")
          early.displayInSideView = true
          early.attachedToID = namedMain.id
          await measure("named-before-add", keep: keep) { ws.addToTabs(early) }
          try ctx.require(ws.attachedSide(of: namedMain) === early, "round \(round): found once it's in the list")
          await measure("named-before-remove", keep: keep) { ws.removeFromTabs(early) }
          // The model's own cost, the drawing left to after: 200 pages added and removed in one turn.
          let many = (0..<200).map { BrowserTab(url: URL(string: "about:blank"), title: "Many \($0)") }
          await measure("add-remove-200", keep: keep) {
            for page in many { ws.addToTabs(page) }
            for page in many { ws.removeFromTabs(page) }
          }
        }

        func median(_ xs: [Double]) -> Double {
          let s = xs.sorted()
          guard !s.isEmpty else { return .nan }
          return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        for name in ["idle", "add", "remove", "pair", "separate", "named-before-add", "named-before-remove", "add-remove-200"] {
          let xs = samples[name] ?? []
          let call = median(xs.map(\.call)), cpu = median(xs.map(\.cpu)), rows = median(xs.map(\.rows))
          ctx.log(String(format: "%@ (n %d): call %.3f ms, main-thread cpu %.1f ms, rows laid out %.0f", name, xs.count, call, cpu, rows))
          ctx.metric("pairs.\(name).call", call)
          ctx.metric("pairs.\(name).cpu", cpu)
          ctx.metric("pairs.\(name).row_layouts", rows, unit: "count")
        }
      }
    }]
  }
}
