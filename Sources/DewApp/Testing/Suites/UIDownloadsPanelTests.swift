#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The right panel's Downloads (`DownloadsSide`): what its header and rows do. Its looks are the `downloads…` UI
/// snapshots'.
extension UISuites {
  func addDownloadsPanelTests(_ s: E2ESuite) {
    s.test("downloads panel: Clear all shows once a download is done and leaves a running one; a finished PDF's row opens it in Dew; "
           + "Back goes to the side home", timeout: 60, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-downloads-panel-\(UUID().uuidString.prefix(8))")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let file = folder.appendingPathComponent("Quarterly report.pdf")
      try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: file)
      let notes = folder.appendingPathComponent("Meeting notes.txt")
      try Data("notes\n".utf8).write(to: notes)
      let running = PanelTestDownload(name: "Design review.mov", destination: nil, state: .inProgress)
      let finished = PanelTestDownload(name: file.lastPathComponent, destination: file, state: .completed)
      let text = PanelTestDownload(name: notes.lastPathComponent, destination: notes, state: .completed)
      let effects = try ctx.unwrap(app.effects, "the window's effects")
      let (wasOpen, wasReveal) = (effects.openFileInApp, effects.revealFileInFinder)
      var openedInApp: [URL] = [], revealed: [URL] = []
      effects.openFileInApp = { openedInApp.append($0) }
      effects.revealFileInFinder = { revealed.append($0) }
      ctx.onCleanup {
        effects.openFileInApp = wasOpen
        effects.revealFileInFinder = wasReveal
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
        running.state = .cancelled
        app.downloads.entry(for: running)?.update(from: running)
        app.downloads.clearInactive()
        if let ws = app.currentWorkspace {
          for tab in ws.tabs where tab.url == file {
            app.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
          }
        }
        try? FileManager.default.removeItem(at: folder)
      }
      app.downloads.start(running)
      panel.sideViewType = .downloadManager
      panel.showing = true
      _ = try await ctx.visibleControl("sideView.downloads.row.\(running.id)", in: w, "the running download's row")
      ctx.expect(E2EViewFrames.frame("sideView.downloads.clearAll", in: w) == nil, "no Clear all while nothing has finished")

      app.downloads.start(finished)
      _ = try await ctx.visibleControl("sideView.downloads.clearAll", in: w, "Clear all, once one has finished")
      let row = try await ctx.visibleControl("sideView.downloads.row.\(finished.id)", in: w, "the finished PDF's row")
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "downloads-panel")

      try await ctx.step("at rest, VoiceOver has the finished row as a button with Show in Finder, the running one with Cancel") {
        let rows = UIScenarios.views(of: DownloadsSide.Row.self, in: w.contentView)
        let done = try ctx.unwrap(rows.first { $0.entry.id == finished.id }, "the finished row")
        let going = try ctx.unwrap(rows.first { $0.entry.id == running.id }, "the running row")
        ctx.expect(done.isAccessibilityElement() && done.accessibilityRole() == .button, "the finished row is a button")
        ctx.expect(done.accessibilityLabel()?.hasPrefix(file.lastPathComponent) == true,
                   "the finished row is named by its file: \(done.accessibilityLabel() ?? "nil")")
        ctx.expect(done.accessibilityCustomActions()?.map(\.name) == ["Show in Finder"],
                   "the finished row's actions: \(done.accessibilityCustomActions()?.map(\.name) ?? [])")
        ctx.expect(going.isAccessibilityElement(), "the running row is an element")
        ctx.expect(going.accessibilityCustomActions()?.map(\.name) == ["Cancel download"],
                   "the running row's actions: \(going.accessibilityCustomActions()?.map(\.name) ?? [])")
      }

      try await ctx.step("a click on the finished PDF's row opens it in a page") {
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
        try await ctx.waitUntil("the PDF in a page", timeout: 5) { app.currentWorkspace?.tabs.contains { $0.url == file } == true }
      }

      try await ctx.step("a click on a finished text file's row opens it in its Mac app, not Finder; its Show in Finder reveals it") {
        panel.sideViewType = .downloadManager
        panel.showing = true
        app.downloads.start(text)
        let row = try await ctx.visibleControl("sideView.downloads.row.\(text.id)", in: w, "the text file's row")
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
        try await ctx.waitUntil("the text file opened in its app", timeout: 3) { openedInApp == [notes] }
        ctx.expect(revealed.isEmpty, "the row's click doesn't show it in Finder: \(revealed)")
        ctx.expect(app.currentWorkspace?.tabs.contains { $0.url == notes } != true, "nor opens it in a page")
        let rows = UIScenarios.views(of: DownloadsSide.Row.self, in: w.contentView)
        let textRow = try ctx.unwrap(rows.first { $0.entry.id == text.id }, "the text file's row view")
        let show = try ctx.unwrap(textRow.accessibilityCustomActions()?.first { $0.name == "Show in Finder" }, "its Show in Finder")
        ctx.expect(show.handler?() == true, "Show in Finder runs")
        ctx.expect(revealed == [notes] && openedInApp == [notes], "Show in Finder reveals it and opens nothing: \(revealed), \(openedInApp)")
      }

      try await ctx.step("Clear all clears the finished ones, keeps the running one, and goes") {
        panel.sideViewType = .downloadManager
        panel.showing = true
        let clear = try await ctx.visibleControl("sideView.downloads.clearAll", in: w, "Clear all")
        await E2EInput.click(at: NSPoint(x: clear.midX, y: clear.midY), in: w)
        try await ctx.waitUntil("only the running one left", timeout: 3) { app.downloads.entries.map(\.id) == [running.id] }
        try await ctx.waitUntil("Clear all gone", timeout: 3) { E2EViewFrames.frame("sideView.downloads.clearAll", in: w) == nil }
      }

      try await ctx.step("Back goes to the side home") {
        let back = try await ctx.visibleControl("sideView.downloads.back", in: w, "Back")
        await E2EInput.click(at: NSPoint(x: back.midX, y: back.midY), in: w)
        try await ctx.waitUntil("the side home", timeout: 3) { panel.sideViewType == .home }
      }
    }
  }
}

/// A download the test sets itself (no page, no engine).
@MainActor
private final class PanelTestDownload: DownloadItem {
  let id = Int.random(in: 1_000_000...9_000_000)
  let url: URL? = URL(string: "https://example.com/e2e-downloads-panel")
  let suggestedFilename: String
  let destination: URL?
  var receivedBytes: Int64 = 300_000_000
  let totalBytes: Int64 = 800_000_000
  var state: DownloadState
  let mimeType = "application/octet-stream"
  let originatingBrowser: BrowserID? = nil
  let danger: DownloadDanger = .none

  init(name: String, destination: URL?, state: DownloadState) {
    suggestedFilename = name
    self.destination = destination
    self.state = state
  }

  func cancel() { state = .cancelled }
  func pause() {}
  func resume() {}
  func keepDangerous() -> Bool { false }
}
