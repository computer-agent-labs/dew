#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `dew snapshot` with and without the frames it reads from Chromium's Annotated Page Content (patch 0012), on real
/// pages and a fixture: whether the engine is asked at all, and what each costs (the page's main thread blocked, the
/// round trip, the engine's own time). Explicit only: it reaches the network. Numbers go to the run's metrics and
/// `page-content-probe.tsv`; each page's snapshots to attachments.
final class PageContentProbeSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("probe-page-content", explicitOnly: true) { s in
      s.summary = "dew snapshot with and without the engine's frames: cost and output on real pages."
      s.test("page content: snapshots with and without the engine's frames on real pages", timeout: 900,
             requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        try await Self.probe(ctx)
      }
    }]
  }

  /// A heartbeat in the page's own world: the longest gap between its tasks while it ran (a gap is the page busy).
  static let heartbeat = """
    (() => { const S = window.__hb || (window.__hb = { max: 0, last: 0, on: false });
      if (!S.port) { const ch = new MessageChannel(); S.port = ch.port2;
        ch.port1.onmessage = () => { const t = performance.now(); if (S.last) S.max = Math.max(S.max, t - S.last); S.last = t; if (S.on) S.port.postMessage(0); }; }
      S.max = 0; S.last = 0; S.on = true; S.port.postMessage(0); return 1; })()
    """
  static let heartbeatEnd = "(() => { const S = window.__hb; if (!S) return -1; S.on = false; return Math.round(S.max * 10) / 10; })()"

  @MainActor static func probe(_ ctx: E2EContext) async throws {
    let (d, _) = try await ctx.shell()
    let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
    try ctx.require(ctx.engine.canReadPageContent, "an engine with Chromium patch 0012")
    let (dewArgs, _) = try await UISuites().dewTool(ctx, delegate)
    @MainActor func dew(_ args: [String]) async -> UISuites.DewResult { await dewArgs(args) }
    let ws = await d.e2eCreateWorkspace(title: "Page content probe")
    ctx.onCleanup {
      DewCommands.engineFramesOff = false
      await d.e2eDeleteWorkspace(id: ws)
    }
    await d.e2eSelectWorkspace(id: ws)

    let pages: [(name: String, url: URL)] = [
      ("github-repo", URL(string: "https://github.com/torvalds/linux")!),
      ("mdn-iframe", URL(string: "https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/iframe")!),
      // Ads: other sites' frames in the viewport.
      ("cnn", URL(string: "https://www.cnn.com")!),
      ("github-login", URL(string: "https://github.com/login")!),
      ("fixture", try ctx.fixture("/dew/page-content.html")),
    ]
    var rows = ["page\tcase\tn\tround_trip_ms\tblocked_ms\tscript_ms\tengine_called\tengine_ms\tengine_call_ms\tmap_ms\tengine_bytes\titems\ttext_bytes"]
    let runs = 5
    let all = ["--all", "--max-chars", "10000000"]
    for (name, url) in pages {
      let opened = await dew(["open", url.absoluteString, "--wait", "--timeout", "30"])
      guard opened.status == 0, let id = (opened.json as? [String: Any])?["id"] as? String else {
        ctx.log("\(name): didn't open (\(opened.stderr))")
        continue
      }
      // Let the page finish what it does after load.
      try? await Task.sleep(for: .seconds(4))
      for (label, extra, off) in [("viewport, frames off", [String](), true), ("viewport, frames on", [], false),
                                  ("--all, frames off", all, true), ("--all, frames on", all, false)] {
        DewCommands.engineFramesOff = off
        defer { DewCommands.engineFramesOff = false }
        var trips: [Double] = [], blocked: [Double] = [], called = 0, last: [String: Any] = [:]
        for run in 0...runs {
          _ = await dew(["js", heartbeat, "--tab", id])
          let t0 = Date()
          let result = await dew(["snapshot", "--tab", id] + extra)
          let trip = Date().timeIntervalSince(t0) * 1000
          let gap = (await dew(["js", heartbeatEnd, "--tab", id]).json as? NSNumber)?.doubleValue ?? -1
          guard result.status == 0, let data = result.json as? [String: Any] else {
            ctx.log("\(name) \(label): failed (\(result.stderr))")
            break
          }
          if run == 0 { continue }  // warm-up
          trips.append(trip)
          blocked.append(gap)
          if (data["cost"] as? [String: Any])?["engine"] != nil { called += 1 }
          last = data
        }
        guard !trips.isEmpty else { continue }
        let text = await dew(["snapshot", "--tab", id] + extra).stdout
        let cost = last["cost"] as? [String: Any] ?? [:], engine = cost["engine"] as? [String: Any] ?? [:]
        func num(_ dict: [String: Any], _ key: String) -> String { (dict[key] as? NSNumber).map { String(format: "%.1f", $0.doubleValue) } ?? "" }
        if off { ctx.expectEqual(called, 0, "\(name) \(label): the engine isn't asked") }
        rows.append([name, label, "\(trips.count)", String(format: "%.1f", trips.percentile(0.5)), String(format: "%.1f", blocked.percentile(0.5)),
                     num(cost, "ms"), "\(called)", num(engine, "engineMs"), num(engine, "callMs"), num(engine, "mapMs"), num(engine, "bytes"),
                     "\((last["items"] as? [Any])?.count ?? 0)", "\(text.utf8.count)"].joined(separator: "\t"))
        ctx.metric("\(name).\(label).round_trip", samples: trips)
        ctx.metric("\(name).\(label).blocked", samples: blocked)
        let file = "\(name)-\(label)".replacingOccurrences(of: ", ", with: "-").replacingOccurrences(of: " ", with: "_")
        _ = ctx.attach(Data(text.utf8), name: file + ".json", allowedWhenPrivate: true)
      }
      _ = await dew(["close", id])
    }
    let table = rows.joined(separator: "\n") + "\n"
    ctx.log(table)
    _ = ctx.attach(Data(table.utf8), name: "page-content-probe.tsv", allowedWhenPrivate: true)
  }
}
