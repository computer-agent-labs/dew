import AppKit
import DewCore

/// Files a step brings down: a command that opens, clicks or types can end in a download in place of a page, or beside it.
/// Its answer says so (name, type, size, the download's number) and doesn't wait for a page that never comes
/// (`DewSettle.Sample.downloadAt`, `waitForLoad`). Which step a file is from: `StepDownloads.step`.
extension DewCommands {
  /// The commands whose step can bring a file down.
  static let commandsThatFetch: Set<String> = ["open", "navigate", "back", "forward", "reload", "click", "type", "fill", "select", "drag", "key", "wait"]
  /// Those running now, oldest first.
  private static var fetching: [(caller: DewCaller, dew: DewCommands, acts: Bool)] = []
  /// How long an answer waits for a file that has begun: a small one is there by then, and a long one says how far it is.
  static let downloadWait: TimeInterval = 3
  /// A click of the person's on the page this recently makes a download theirs.
  static let personClickWindow: TimeInterval = 2

  /// Runs `body` (the command `name`), then says in its answer, or in its failure, which files came down.
  func notingDownloads(_ name: String, _ body: () async throws -> Output) async throws -> Output {
    guard Self.commandsThatFetch.contains(name), let caller = DewCaller.current else { return try await body() }
    caller.openBefore = Set((try? app)?.library.allTabs.map(\.id) ?? [])
    Self.fetching.append((caller, self, name != "wait"))
    defer { Self.fetching.removeAll { $0.caller === caller } }
    do {
      var output = try await body()
      guard let said = await saidDownloads(of: caller) else { return output }
      output.text += "\n" + said.text
      if var data = output.data as? [String: Any] {
        data["downloads"] = said.data
        output.data = data
      }
      return output
    } catch var failure as Failure {
      guard let said = await saidDownloads(of: caller) else { throw failure }
      failure.message += "\n" + said.text
      if var data = failure.data as? [String: Any] {
        data["downloads"] = said.data
        failure.data = data
      }
      throw failure
    }
  }

  /// What came down in `caller`'s step, once it's here or `downloadWait` has passed; nil when nothing did.
  private func saidDownloads(of caller: DewCaller) async -> (text: String, data: [[String: Any]])? {
    guard !caller.downloads.isEmpty else { return nil }
    let limit = Date().addingTimeInterval(Self.downloadWait)
    while Date() < limit, !Task.isCancelled, caller.downloads.contains(where: { !$0.report.isOver }) {
      try? await Task.sleep(for: .milliseconds(50))
    }
    let reports = caller.downloads.map(\.report)
    return (reports.map(\.text).joined(separator: "\n"), reports.map(\.data))
  }

  /// A download began on `tab` (a page an agent may see): the step it's from, if one, says so in its answer.
  static func downloadStarted(_ entry: DownloadEntry, _ item: any DownloadItem, from tab: BrowserTab, in app: AppState) {
    guard !fetching.isEmpty else { return }
    // A pop-up's own click counts as much as its page's.
    let views = [app.runtime.browser(for: tab)?.view, app.runtime.popupHandle(for: tab)?.view].compactMap { $0 }
    let personActs = fetching.contains { $0.dew.presence.isPaused(tab.id) }
      || views.contains { LinkClickModifiers.shared.clicked(in: $0, within: personClickWindow) }
    let steps = fetching.map { running in
      let popups = running.caller.touchedPopups.compactMap { app.runtime.agentPopup($0)?.opener.id }
      return StepDownloads.Step(run: running.caller.process, pages: Set(running.caller.touched + popups), openBefore: running.caller.openBefore, acts: running.acts)
    }
    guard let step = StepDownloads.step(for: tab.id, opener: tab.liveState.opener?.id, agentsPage: AgentHub.isAgentPage(tab), personActs: personActs,
                                        among: steps) else { return }
    entry.broughtBy = steps[step].run
    entry.broughtFrom = (tab.id, tab.url, item.url)
    fetching[step].caller.downloads.append(entry)
  }
}

extension DownloadEntry {
  /// What a command's answer says of it.
  var report: StepDownloads.Report {
    StepDownloads.Report(id: id, name: filename, mimeType: mimeType, received: received, total: total, state: state, flagged: danger != .none)
  }
}
