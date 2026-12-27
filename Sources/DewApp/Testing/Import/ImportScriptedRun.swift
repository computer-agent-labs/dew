#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `--ui-import-browser=<browser>[:<kind>,<kind>…]`: imports from a browser on this Mac through the real flow (the
/// modal, its permission steps, the read, the apply), then writes what came in to
/// `<user data dir>/browser-import-report.json` — counts and structure only, never titles, addresses, cookie values or
/// passwords — and, with `--ui-import-browser-quit`, quits. For checking every browser's import on a real Mac into a
/// throwaway profile. `--ui-import-browser-no-prompt` stops at the first macOS prompt instead of bringing it up (and
/// leaves out the Keychain kinds), for unattended runs; `--ui-import-browser-open-only` only opens the import (and counts);
/// `--ui-import-browser-profile=<folder>` imports that profile ("Default", "Profile 1") instead of all listed profiles.
/// Extensions come over only when the spec names them (`chrome:extensions`): they install for real, and the report says
/// how each one went (by store id) once all were tried, or after 5 minutes, with the list's picture
/// (`extensions-list.png`). `--ui-import-browser-home=<dir>` reads the browser's data under that home instead of this
/// Mac's (a copy of a profile, changed for a check); `--ui-import-browser-allow-more` then answers Dew's prompt for one
/// whose current version asks for more with Allow (`extensions-asks-for-more.png`) and reports again once it's in. 12 s
/// later it counts the tabs open (`tabsAfterInstalls`: none come from the installs) and takes the window
/// (`after-installs.png`).
@MainActor
enum ImportScriptedRun {
  static func run(spec: String, importer: ImportSystem, app: AppState, reportDirectory: URL, noPrompt: Bool, openOnly: Bool = false,
                  profileFolder: String? = nil, home: String? = nil, allowMore: Bool = false, quitWhenDone: Bool) {
    let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
    guard let browser = parts.first.flatMap(ImportBrowser.init(rawValue:)) else {
      print("BROWSER-IMPORT unknown browser \(spec)")
      if quitWhenDone { NSApp.terminate(nil) }
      return
    }
    var types = parts.count > 1 ? Set(parts[1].split(separator: ",").compactMap { ImportDataType(rawValue: String($0)) }) : Set(browser.supportedTypes)
    if parts.count < 2 { types.subtract([.extensions]) } // real installs: only when asked for
    if let home { importer.locator = BrowserImportLocator(homeDirectory: URL(fileURLWithPath: (home as NSString).expandingTildeInPath)) }
    if noPrompt { types = types.filter { !browser.permissions(for: $0).contains(.keychain) } }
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
      if openOnly {
        report["profile"] = flow.profile?.directory.lastPathComponent
        report["scan"] = scanReport(flow.scan)
        if let extensions = importer.commands.extensions {
          report["unpackedRecorded"] = extensions.unpackedRecord.entries.count
          report["unpackedPageOpen"] = app.library.workspaces.contains { $0.tabs.contains { $0.dewPage == .unpackedExtensions } }
          report["unpackedPageInFront"] = app.currentWorkspace?.primaryTab?.dewPage == .unpackedExtensions
        }
        report["stoppedAt"] = "open"
        finish(report, directory: reportDirectory, quit: quitWhenDone)
        return
      }
      importer.startImport(flow)
      // A folder grant can finish the profile count after the first click. Answer only this
      // run's picker. Without a folder the script keeps the browser's full initial selection.
      let done = await wait(seconds: 30 * 60) {
        if flow.stage == .profiles {
          guard importer.isShowingFlow(flow), let pending = flow.pendingProfileTypes else { return true }
          if let profileFolder {
            guard let profile = flow.profiles.first(where: { $0.directory.lastPathComponent == profileFolder }) else { return true }
            importer.selectProfile(profile, in: flow)
          } else {
            flow.confirmProfiles()
          }
          importer.startImport(flow, types: pending)
          return flow.stage == .profiles
        }
        return flow.stage != .importing && flow.access != .checking
          && (flow.summary != nil || flow.problem != nil || flow.access == .waitingForBrowserData || flow.access == .waitingForFullDiskAccess)
      }
      if flow.stage == .profiles { report["stoppedAt"] = "profile" }
      report["profile"] = flow.profile?.directory.lastPathComponent
      report["scan"] = scanReport(flow.scan)
      report["finished"] = done && flow.stage != .profiles
      report["seconds"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
      report["prompts"] = flow.promptLog.map(\.rawValue)
      report["accessAfter"] = String(describing: flow.access)
      if let problem = flow.problem { report["problem"] = ["kind": String(describing: problem.kind), "kinds": problem.kinds.map(\.rawValue).sorted()] }
      if let summary = flow.summary { report["summary"] = summaryReport(summary) }
      report["library"] = libraryReport(app.library)
      // Extensions from folders: how many the record has, and whether their page is open (counts only).
      if let extensions = importer.commands.extensions {
        report["unpackedRecorded"] = extensions.unpackedRecord.entries.count
        report["unpackedPageOpen"] = app.library.workspaces.contains { $0.tabs.contains { $0.dewPage == .unpackedExtensions } }
      }
      if let installer = flow.installer {
        let started = Date()
        _ = await wait(seconds: 5 * 60) { installer.isFinished || installer.handledCount == installer.total }
        report["extensionInstalls"] = installer.items.map { ["id": $0.id, "on": $0.ext.isEnabled, "state": stateName($0.state)] as [String: Any] }
        report["extensionSeconds"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
        report["extensionsInstalled"] = installer.items.filter { importer.commands.extensions?.model.info($0.id) != nil }.map(\.id)
        report["extensionsActiveHere"] = installer.items.filter { item in
          importer.commands.extensions.map { $0.model.isActive(item.id, in: $0.currentWorkspaceID) } ?? false
        }.map(\.id)
        report["defaultAdBlocker"] = importer.commands.extensions?.currentAdBlocker
        report["defaultPasswordManager"] = importer.commands.extensions?.currentPasswordManager
        try? await Task.sleep(nanoseconds: 500_000_000)
        snapshot(app, "extensions-list", in: reportDirectory)
        if flow.stage == .finished, importer.isShowingFlow(flow) { importer.finishImport(flow) }
        if allowMore, !installer.awaitingApproval.isEmpty, let extensions = importer.commands.extensions {
          report["promptShown"] = await wait(seconds: 30) { extensions.pendingPrompt != nil }
          report["promptLines"] = extensions.pendingPrompt?.lines.count
          try? await Task.sleep(nanoseconds: 800_000_000) // the prompt ignores a yes right as it shows
          snapshot(app, "extensions-asks-for-more", in: reportDirectory)
          extensions.answerExtensionPrompt(allow: true)
          _ = await wait(seconds: 120) { installer.isFinished }
          report["extensionInstallsAfterAllow"] = installer.items.map { ["id": $0.id, "state": stateName($0.state)] }
          report["extensionsInstalledAfterAllow"] = installer.items.filter { extensions.model.info($0.id) != nil }.map(\.id)
        }
      }
      if flow.stage == .finished, importer.isShowingFlow(flow) { importer.finishImport(flow) }
      if flow.installer != nil {
        // What the installs left open (an extension's welcome page closes unseen): 12 s past the last one, its window.
        try? await Task.sleep(nanoseconds: 12_000_000_000)
        report["tabsAfterInstalls"] = app.library.regularVisibleWorkspaces.reduce(0) { $0 + $1.tabs.count }
        snapshot(app, "after-installs", in: reportDirectory)
      }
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
      result["spaces"] = spaces.workspaces.map { ["tabs": $0.tabs.count, "locked": $0.tabs.filter(\.pinned).count,
                                                  "inFolders": $0.tabs.filter { !$0.folders.isEmpty }.count,
                                                  "side": $0.tabs.filter(\.displayInSideView).count] }
      result["favorites"] = spaces.favorites.count
    }
    return result
  }

  private static func summaryReport(_ summary: BrowserImportSummary) -> [String: Any] {
    ["historyItems": summary.historyItems, "visits": summary.visits, "bookmarks": summary.bookmarks, "shelves": summary.shelves,
     "workspaces": summary.workspaces, "tabs": summary.tabs, "lockedPages": summary.pinnedPages, "folders": summary.folders,
     "sidePages": summary.sidePages, "applets": summary.favorites, "cookies": summary.cookies, "passwords": summary.passwords,
     "extensions": summary.extensions.count, "succeeded": summary.succeeded.map(\.rawValue).sorted(),
     "failures": Dictionary(uniqueKeysWithValues: summary.failures.map { ($0.key.rawValue, errorKind($0.value)) })]
  }

  private static func libraryReport(_ library: BrowserLibrary) -> [String: Any] {
    ["applets": library.favorites(in: .shared).count,
     "workspaces": library.regularVisibleWorkspaces.map { workspace -> [String: Any] in
       ["tabs": workspace.tabs.count, "locked": workspace.tabs.filter(\.pinned).count, "side": workspace.tabs.filter(\.displayInSideView).count,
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

  private static func snapshot(_ app: AppState, _ name: String, in directory: URL) {
    guard let window = app.window else { return }
    _ = WindowSnapshot.write(window: window, to: directory.appendingPathComponent("\(name).png"))
  }

  private static func stateName(_ state: ImportExtensionState) -> String {
    switch state {
    case .waiting: return "waiting"
    case .adding: return "adding"
    case .added: return "added"
    case .needsApproval(let lines): return "needsApproval(\(lines.count))"
    case .declined: return "declined"
    case .notOnStore: return "notOnStore"
    case .storePage: return "storePage"
    case .stopped: return "stopped"
    }
  }

  private static func errorKind(_ error: BrowserImportError) -> String {
    switch error {
    case .notFound: return "notFound"
    case .permissionDenied: return "permissionDenied"
    case .keychainDenied: return "keychainDenied"
    case .unreadable: return "unreadable"
    case .unsupported: return "unsupported"
    // lint: spelling-ok the state's name, as its case (`.cancelled`, Apple's spelling)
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
