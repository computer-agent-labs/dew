import AppKit
import DewCore

/// `--ui-import-browser=<browser>[:<kind>,<kind>…]`: imports from a browser on this Mac through the real flow (the
/// modal, its permission steps, the read, the apply), then writes what came in to
/// `<user data dir>/browser-import-report.json` — counts and structure only, never titles, addresses, cookie values or
/// passwords — and, with `--ui-import-browser-quit`, quits. For checking every browser's import on a real Mac into a
/// throwaway profile. `--ui-import-browser-no-prompt` stops at the first macOS prompt instead of bringing it up (and
/// leaves out the Keychain kinds), for unattended runs; `--ui-import-browser-open-only` only opens the import (and counts);
/// `--ui-import-browser-profile=<folder>` imports that profile ("Default", "Profile 1") instead of the last used one.
@MainActor
enum ImportScriptedRun {
  static func run(spec: String, importer: ImportSystem, app: AppState, reportDirectory: URL, noPrompt: Bool, openOnly: Bool = false,
                  profileFolder: String? = nil, quitWhenDone: Bool) {
    let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
    guard let browser = parts.first.flatMap(ImportBrowser.init(rawValue:)) else {
      print("BROWSER-IMPORT unknown browser \(spec)")
      if quitWhenDone { NSApp.terminate(nil) }
      return
    }
    var types = parts.count > 1 ? Set(parts[1].split(separator: ",").compactMap { ImportDataType(rawValue: String($0)) }) : Set(browser.supportedTypes)
    types.subtract([.extensions]) // the offer opens Web Store pages
    if noPrompt { types.subtract([.cookies, .passwords]) }
    Task { @MainActor in
      let started = Date()
      var report: [String: Any] = ["browser": browser.rawValue, "requested": types.map(\.rawValue).sorted(),
                                   "startedAt": ISO8601DateFormatter().string(from: started)]
      importer.presentImport(browser: browser)
      try? await Task.sleep(nanoseconds: 300_000_000)
      guard let flow = importer.currentFlow else {
        finish(report, directory: reportDirectory, quit: quitWhenDone)
        return
      }
      flow.selectedTypes = types.intersection(browser.supportedTypes)
      report["accessBefore"] = String(describing: flow.access)
      report["upcomingPrompts"] = flow.upcomingPrompts.map(\.rawValue)
      if noPrompt, flow.access != .ready {
        report["stoppedAt"] = "permission"
        finish(report, directory: reportDirectory, quit: quitWhenDone)
        return
      }
      _ = await wait(seconds: 60) { !flow.scanning }
      if let profileFolder, let profile = flow.profiles.first(where: { $0.directory.lastPathComponent == profileFolder }) {
        importer.selectProfile(profile, in: flow)
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await wait(seconds: 60) { !flow.scanning }
      }
      report["profile"] = flow.profile?.directory.lastPathComponent
      report["scan"] = scanReport(flow.scan)
      if openOnly {
        report["stoppedAt"] = "open"
        finish(report, directory: reportDirectory, quit: quitWhenDone)
        return
      }
      importer.startImport(flow)
      let done = await wait(seconds: 30 * 60) {
        flow.stage != .importing && flow.access != .checking
          && (flow.summary != nil || flow.problem != nil || flow.access == .waitingForBrowserData || flow.access == .waitingForFullDiskAccess)
      }
      report["finished"] = done
      report["seconds"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
      report["prompts"] = flow.promptLog.map(\.rawValue)
      report["accessAfter"] = String(describing: flow.access)
      if let problem = flow.problem { report["problem"] = ["kind": String(describing: problem.kind), "kinds": problem.kinds.map(\.rawValue).sorted()] }
      if let summary = flow.summary { report["summary"] = summaryReport(summary) }
      report["library"] = libraryReport(app.library)
      if flow.stage == .extensions { importer.finishExtensions(flow) }
      finish(report, directory: reportDirectory, quit: quitWhenDone)
    }
  }

  private static func wait(seconds: Double, until condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(nanoseconds: 200_000_000)
    }
    return condition()
  }

  private static func scanReport(_ scan: BrowserImportScan?) -> [String: Any] {
    guard let scan else { return [:] }
    var result: [String: Any] = ["profiles": scan.profiles.count, "blocked": scan.blocked, "summary": scan.summary,
                                 "counts": Dictionary(uniqueKeysWithValues: scan.counts.map { ($0.key.rawValue, $0.value) })]
    if let spaces = scan.spaces {
      result["spaces"] = spaces.workspaces.map { ["tabs": $0.tabs.count, "locked": $0.tabs.filter(\.locked).count,
                                                  "inFolders": $0.tabs.filter { !$0.folders.isEmpty }.count,
                                                  "side": $0.tabs.filter(\.displayInSideView).count] }
      result["favorites"] = spaces.applets.count
    }
    return result
  }

  private static func summaryReport(_ summary: BrowserImportSummary) -> [String: Any] {
    ["historyItems": summary.historyItems, "visits": summary.visits, "bookmarks": summary.bookmarks, "tags": summary.tags,
     "workspaces": summary.workspaces, "tabs": summary.tabs, "lockedPages": summary.lockedPages, "folders": summary.folders,
     "sidePages": summary.sidePages, "applets": summary.applets, "cookies": summary.cookies, "passwords": summary.passwords,
     "extensions": summary.extensions.count, "succeeded": summary.succeeded.map(\.rawValue).sorted(),
     "failures": Dictionary(uniqueKeysWithValues: summary.failures.map { ($0.key.rawValue, errorKind($0.value)) })]
  }

  private static func libraryReport(_ library: BrowserLibrary) -> [String: Any] {
    ["applets": library.applets(in: .shared).count,
     "workspaces": library.regularVisibleWorkspaces.map { workspace -> [String: Any] in
       ["tabs": workspace.tabs.count, "locked": workspace.tabs.filter(\.locked).count, "side": workspace.tabs.filter(\.displayInSideView).count,
        "folders": workspace.folders.count, "dividers": workspace.folders.reduce(0) { $0 + $1.dividers.count },
        "inFolders": workspace.tabs.filter { FolderLayout.folder(of: $0) != nil }.count,
        "icon": iconKind(workspace.icon ?? "")]
     }]
  }

  private static func iconKind(_ icon: String) -> String {
    if icon.isEmpty { return "none" }
    if icon.hasSuffix(".circle.fill"), Int(icon.prefix { $0.isNumber }) != nil { return "numbered" }
    return icon.unicodeScalars.first?.properties.isEmojiPresentation == true || icon.count == 1 ? "emoji" : "symbol"
  }

  private static func errorKind(_ error: BrowserImportError) -> String {
    switch error {
    case .notFound: return "notFound"
    case .permissionDenied: return "permissionDenied"
    case .keychainDenied: return "keychainDenied"
    case .unreadable: return "unreadable"
    case .unsupported: return "unsupported"
    case .cancelled: return "cancelled"
    }
  }

  private static func finish(_ report: [String: Any], directory: URL, quit: Bool) {
    let file = directory.appendingPathComponent("browser-import-report.json", isDirectory: false)
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: file, options: .atomic)
    }
    print("BROWSER-IMPORT done -> \(file.path)")
    if quit {
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        NSApp.terminate(nil)
      }
    }
  }
}
