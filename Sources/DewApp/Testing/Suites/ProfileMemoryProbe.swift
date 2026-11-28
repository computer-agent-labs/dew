#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Diagnostics (explicit only): the main process's memory on a real profile. Checkpoints — right after launch, once the
/// history index has loaded, and settled — record the main-process phys_footprint (counts and sizes only). With
/// `--mem-wait-sampler` each checkpoint writes `checkpoint-<n>-<name>` (the pid) into the output directory and waits for
/// `…done` from an outside sampler (`scripts/mem-sampler.sh`: footprint / vmmap --summary / heap class totals).
/// Run on a private copy: `scripts/run-perf.sh --realworld --profile DIR --steps perf-profile-memory:mem --functional`.
final class ProfileMemoryProbes: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-profile-memory", explicitOnly: true) { s in
      s.summary = "Main-process memory at launch, after the history index loaded, and settled (counts and sizes only)."
      s.test("main-process memory checkpoints", timeout: 900, requires: [.shellDriver]) { ctx in
        guard let d = E2EDrivers.shell, let app = (d as? E2EShellAdapter)?.app else { try ctx.skip("needs the AppState shell adapter") }
        await d.e2eWaitUntilReady()
        _ = await ctx.poll(timeout: 20) { ctx.runner.timeline.marks["firstPageDisplayed"] != nil }
        let waitSampler = ctx.runner.options.passthroughSwitches["mem-wait-sampler"] != nil
        var n = 0
        @MainActor func checkpoint(_ name: String) async {
          n += 1
          let mb = (E2EProcess.snapshot().footprintByClass()["main"]?.mb) ?? -1
          ctx.metric("mem.\(name).main_footprint_mb", mb, unit: "MB")
          ctx.log(String(format: "checkpoint %d %@: main %.1f MB, process up %.1f s", n, name, mb, Date().timeIntervalSince(E2EProcessStart.date)))
          guard waitSampler else { return }
          let file = ctx.runner.outputDirectory.appendingPathComponent("checkpoint-\(n)-\(name)")
          try? "\(ProcessInfo.processInfo.processIdentifier)\n".write(to: file, atomically: true, encoding: .utf8)
          let done = file.appendingPathExtension("done")
          let sampled = await ctx.poll(timeout: 240, interval: 0.5) { FileManager.default.fileExists(atPath: done.path) }
          if !sampled { ctx.log("checkpoint \(name): no sampler answer within 240 s") }
        }
        await checkpoint("launch")
        let loaded = await ctx.poll(timeout: 120, interval: 0.1) { app.historyIndex.isLoaded }
        ctx.expect(loaded, "history index loaded")
        await ctx.sleep(3)
        ctx.metric("mem.history_entries", Double(app.historyIndex.entries.count), unit: "count")
        ctx.metric("mem.workspaces", Double(app.library.workspaces.count + app.library.archivedWorkspaces.count), unit: "count")
        ctx.metric("mem.pages", Double((app.library.workspaces + app.library.archivedWorkspaces).reduce(0) { $0 + $1.tabs.count }), unit: "count")
        ctx.metric("mem.live_browsers", Double(d.e2eLiveBrowserCount() ?? -1), unit: "count")
        await checkpoint("history-loaded")
        await ctx.sleep(20)
        await checkpoint("settled")
        let favicons = FaviconLoader.shared.memorySummary
        ctx.metric("mem.favicon_entries", Double(favicons.entries), unit: "count")
        ctx.metric("mem.favicon_images", Double(favicons.images), unit: "count")
        ctx.metric("mem.favicon_largest_rep_mpixels", Double(favicons.pixels) / 1e6, unit: "Mpx")

        // What the big structures cost: build a second copy of each, measure the footprint while holding it.
        @MainActor func mainMB() -> Double { E2EProcess.snapshot().footprintByClass()["main"]?.mb ?? -1 }
        @MainActor func held<T>(_ name: String, _ build: () async throws -> T) async -> T? {
          let before = mainMB()
          let value = try? await build()
          await ctx.sleep(1)
          let delta = mainMB() - before
          ctx.metric("mem.copy.\(name)_mb", delta, unit: "MB")
          ctx.log(String(format: "a second %@ holds %+.1f MB", name, delta))
          return value
        }
        let snapshot = await held("history_index_snapshot") { try await app.history.indexSnapshot() }
        let cache = LazySearchIndexCache()
        let entries = snapshot?.entries ?? app.historyIndex.entries
        _ = await held("lazy_search_tokens") { await cache.prewarm(entries) }
        _ = await held("lazy_search_derived_lists") { await cache.prewarmIndexes(history: entries, pendingTabIDs: [], now: Date()) }
        let library = await held("library_model") { try SessionStore.loadLibrary(from: app.database) }
        ctx.log("held: \(snapshot?.entries.count ?? -1) history entries, \(cache.table.count) token sets, \(library?.workspaces.count ?? -1) workspaces")
        await checkpoint("with-copies")
      }
    }]
  }
}
