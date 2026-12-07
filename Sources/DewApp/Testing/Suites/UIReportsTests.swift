#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import OSLog

/// Help's reports against the mock server: the crash note's Report it, the send sheet,
/// what reaches the server, the notice when the Dew team answers, and Your reports with the thread. Screenshots of each.
extension UISuites {
  func addReportsTests(_ s: E2ESuite) {
    s.test("reports: Report it on the crash note opens the send sheet with the crash report ticked; Send files it with exactly what the sheet showed; the team's answer is noticed once and reads in Your reports",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "reports@example.com", name: "Reporter")
      let bundleID = try ctx.unwrap(Bundle.main.bundleIdentifier, "bundle id")
      let appName = Bundle.main.executableURL?.lastPathComponent ?? "Dew"

      let directories = ReportSheetView.crashDirectories
      let notice = backend.reports.onNotice
      var notices: [String] = []
      backend.reports.onNotice = { report in notices.append(report.code); notice?(report) }
      let scheme = app.preferences.colorScheme
      ctx.onCleanup {
        app.colorScheme = scheme
        ReportSheetView.crashDirectories = directories
        backend.reports.onNotice = notice
        backend.reports.drafts = [:]
        env.modals.dismiss()
        app.crashNote = CrashNote.pending(in: app.defaults)
      }

      // A made-up previous run that crashed, its report in a folder of the test's own, naming the home folder.
      let root = URL(fileURLWithPath: "/tmp/reports-e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
      let reports = root.appendingPathComponent("DiagnosticReports", isDirectory: true)
      try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: root) }
      ReportSheetView.crashDirectories = [reports]
      let boot = CrashReports.currentRun().bootSession
      let launched = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 3600)
      let run = CrashReports.Run(pid: 5151, launchedAt: launched, bootSession: boot)
      let file = reports.appendingPathComponent("\(appName)-2026-11-05-101010.ips")
      let report = Self.crashReport(bundleID: bundleID, appName: appName, pid: 5151, launched: launched, boot: boot ?? "")
        .replacingOccurrences(of: "\"threads\" : []", with: "\"crashReporterKey\" : \"MAC-KEY\",\n  \"procPath\" : \"\(NSHomeDirectory())/Applications/Dew.app\",\n  \"threads\" : []")
      try Data(report.utf8).write(to: file)
      await AppDelegate.lookAtPreviousRun(run, in: [reports], appName: appName, appBundleID: bundleID, app: app)
      ctx.expectEqual(app.crashNote?.kind, .appQuit, "the crash note")
      try await ctx.waitUntil("Report it on the note", timeout: 3) { E2EViewFrames.frame("sidebar.crashNote.reportIt", in: w) != nil }
      ctx.capture(w, "reports-crash-note")

      // What the person wrote (typing needs the app in front; the sheet takes the kept draft).
      backend.reports.drafts[.problem] = "Pages go blank after my Mac wakes from sleep."
      // The card slides in: click once it's still (two reads 0.25 s apart agree).
      var reportIt = try ctx.unwrap(E2EViewFrames.frame("sidebar.crashNote.reportIt", in: w), "Report it")
      try await ctx.waitUntil("the card settles", timeout: 3) {
        await ctx.sleep(0.25)
        guard let now = E2EViewFrames.frame("sidebar.crashNote.reportIt", in: w) else { return false }
        defer { reportIt = now }
        return now == reportIt
      }
      await E2EInput.click(at: NSPoint(x: reportIt.midX, y: reportIt.midY), in: w)
      try await ctx.waitUntil("the send sheet", timeout: 3) {
        if case .report(let request)? = env.modals.modal { return request.fromCrashNote } else { return false }
      }
      try await ctx.waitUntil("its crash report, ticked", timeout: 5) { E2EViewFrames.frame("report.includeCrash", in: w) != nil }
      await ctx.sleep(0.4)
      ctx.capture(w, "reports-send-sheet")

      let send = try ctx.unwrap(E2EViewFrames.frame("report.send", in: w), "Send")
      await E2EInput.click(at: NSPoint(x: send.midX, y: send.midY), in: w)
      // Send waits for Dew's log (up to ReportBundle.logWait), which the first read after launch can take seconds over.
      try await ctx.waitUntil("the report reached the server", timeout: 25) {
        (try? await E2EDew.mock(ctx, "GET", "/__mock/reports"))?.array?.count == 1
      }
      let sent = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.first, "the sent report")
      let code = try ctx.unwrap(sent["code"].string, "the report's code")
      ctx.expect(code.range(of: "^DEW-[0-9A-HJKMNP-TV-Z]{4}$", options: .regularExpression) != nil, "named DEW- and 4 random characters (\(code))")
      ctx.expectEqual(backend.reports.reports.first?.code, code, "the app has it by that code")
      ctx.expectEqual(sent["kind"].string, "problem", "a problem")
      ctx.expectEqual(sent["text"].string, "Pages go blank after my Mac wakes from sleep.", "the person's words")
      ctx.expectEqual(sent["app"]["version"].string, ReportDetails.current().app.version, "the version the sheet showed")
      ctx.expectEqual(sent["mac"]["model"].string, ReportDetails.current().mac.model, "the Mac the sheet showed")
      ctx.expectEqual(sent["crash"]["name"].string, file.lastPathComponent, "the crash report")
      let crashText = sent["crash"]["text"].string ?? ""
      ctx.expect(!crashText.isEmpty && !crashText.contains(NSHomeDirectory()), "the home folder is taken out")
      ctx.expect(!crashText.contains("MAC-KEY"), "the Mac's crash-reporter id is taken out")
      try await ctx.waitUntil("the sheet closes and the note goes", timeout: 3) { env.modals.modal == nil && app.crashNote == nil }
      ctx.expect(backend.reports.drafts[.problem] == nil, "the draft is gone")

      // The Dew team asks a question (the dashboard's functions, mocked): noticed once.
      try await E2EDew.mock(ctx, "POST", "/__mock/report-status", body: ["code": code, "status": "needs_info"])
      try await E2EDew.mock(ctx, "POST", "/__mock/report-reply", body: ["code": code, "text": "Which site was open when it went blank?"])
      await backend.reports.refresh()
      ctx.expectEqual(notices, [code], "one notice")
      ctx.expectEqual(backend.reports.unread, 1, "unread")
      await backend.reports.refresh()
      ctx.expectEqual(notices, [code], "not twice")

      env.modals.present(.help)
      await ctx.sleep(0.6)
      ctx.capture(w, "reports-help")
      app.colorScheme = .light
      env.modals.present(.reports(code: nil))
      try await ctx.waitUntil("the report in the list", timeout: 5) { E2EViewFrames.frame("reports.row.\(code)", in: w) != nil }
      await ctx.sleep(0.4)
      ctx.capture(w, "reports-list")
      app.colorScheme = .dark
      await ctx.sleep(0.8)
      ctx.capture(w, "reports-list-dark")
      app.colorScheme = .light
      await ctx.sleep(0.8)
      let row = try ctx.unwrap(E2EViewFrames.frame("reports.row.\(code)", in: w), "the row")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("read: no longer unread", timeout: 5) { backend.reports.unread == 0 }
      await ctx.sleep(0.4)
      ctx.capture(w, "reports-thread")
      app.colorScheme = .dark
      await ctx.sleep(0.8)
      ctx.capture(w, "reports-thread-dark")
      app.colorScheme = .light
      let state = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.first, "the report")
      ctx.expectEqual(state["unread"].bool, false, "the server knows it was seen")
    }

    s.test("reports: a Dew team reply's Show me opens Settings at the switch and points at it as the Dew team, with its ✓ once it's flipped; a sidebar control shows in a hidden sidebar; a button this version doesn't know is a line above the others; a reply's buttons sit side by side at one width, trailing, their titles whole",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "show@example.com", name: "Show")
      let scheme = app.preferences.colorScheme
      let previews = try ctx.unwrap(DewSettings.setting("preview-links")?.get(env), "Show a link's address on hover")
      let sidebar = app.layout.showLeftPanel
      let floating = app.layout.leftPanelFloatingEnabled
      ctx.onCleanup {
        GuidePlayer.shared.end()
        env.modals.dismiss()
        _ = try? DewSettings.set("preview-links", to: previews, env: env)
        app.layout.showLeftPanel = sidebar
        app.layout.leftPanelFloatingEnabled = floating
        app.colorScheme = scheme
      }
      app.colorScheme = .light
      _ = try DewSettings.set("preview-links", to: "false", env: env)

      let sent = try await backend.reports.send(DewReportSubmission(kind: .problem, text: "I can't see where a link goes before I click it.",
                                                                    app: ReportDetails.current().app, mac: ReportDetails.current().mac))
      try await E2EDew.mock(ctx, "POST", "/__mock/report-reply", body: [
        "code": sent.code,
        "text": "You can have a link's address show when you hover it: it's in Settings › Pages & Links. New workspace, in the sidebar, makes one for each project.",
        "show": [["anchor": "settings.preview-links", "label": "Link address", "note": "Turn this on to see a link's address when you hover it."],
                 ["anchor": "sidebar.newWorkspace"]],
      ])
      // As a newer server would send: a control this version doesn't have, beside one it does.
      try await E2EDew.mock(ctx, "POST", "/__mock/report-reply", body: [
        "code": sent.code, "text": "There's a newer way to do it, too.", "unchecked": true,
        "show": [["anchor": "settings.from-a-newer-dew"], ["anchor": "settings.preview-links"]],
      ])
      // Three, their labels near the most the server takes (`ReportShow.titleRoom`).
      try await E2EDew.mock(ctx, "POST", "/__mock/report-reply", body: [
        "code": sent.code, "text": "Or any of these.",
        "show": [["anchor": "settings.preview-links", "label": "Mouse over a link"], ["anchor": "settings.peek-favorite-links", "label": "Peek a favorite"],
                 ["anchor": "settings.link-preview", "label": "Hover over a link"]],
      ])
      await backend.reports.refresh()
      @MainActor func openThread() async throws {
        env.modals.present(.reports(code: sent.code))
        try await ctx.waitUntil("the thread's buttons", timeout: 5) { E2EViewFrames.frame("report.thread.show.2.2", in: w) != nil }
        await ctx.sleep(0.4)
      }
      try await openThread()
      // Design rule K3: each reply's buttons side by side at one width (128 pt at least), at the row's trailing end, their titles whole.
      @MainActor func button(_ id: String) throws -> PromptCard.ActionButton {
        // The id is on a probe the button holds (`ViewAnchors.tag`).
        try ctx.unwrap(E2EViewFrames.taggedView(id, in: w)?.superview as? PromptCard.ActionButton, id)
      }
      let rows = [["report.thread.show.0.0", "report.thread.show.0.1"], ["report.thread.show.1.0"],
                  ["report.thread.show.2.0", "report.thread.show.2.1", "report.thread.show.2.2"]]
      for ids in rows {
        let views = try ids.map(button)
        let frames = views.map { $0.convert($0.bounds, to: nil) }
        ctx.expect(Set(frames.map { $0.width.rounded() }).count == 1 && frames[0].width >= 128, "\(ids): one width, 128 pt at least (\(frames.map(\.width)))")
        ctx.expect(Set(frames.map { $0.minY.rounded() }).count == 1, "\(ids): side by side, not stacked")
        ctx.expect(zip(frames, frames.dropFirst()).allSatisfy { abs($1.minX - $0.maxX - 8) < 0.5 }, "\(ids): 8 pt apart")
        let row = try ctx.unwrap(views[0].superview, "the row")
        ctx.expect(abs(row.convert(row.bounds, to: nil).maxX - frames.last!.maxX) < 0.5, "\(ids): at the row's trailing end")
        for view in views { ctx.expect(view.idealWidth <= view.bounds.width + 0.5, "\(ids): its title whole (\(view.idealWidth) in \(view.bounds.width))") }
      }
      ctx.expectEqual((try button("report.thread.show.1.0")).accessibilityLabel(), "Show me", "one button says Show me")
      ctx.expectEqual((try button("report.thread.show.0.1")).accessibilityLabel(), "New workspace", "among several, a control's name")
      // Design rule W4: the line for a button this version doesn't know sits above its reply's buttons, not under them.
      let line = try ctx.unwrap(E2EViewFrames.taggedView("report.thread.show.1.line", in: w)?.superview, "the line for a button this version doesn't know")
      let single = try button("report.thread.show.1.0")
      ctx.expect(line.convert(line.bounds, to: nil).minY >= single.convert(single.bounds, to: nil).maxY - 0.5, "the line above the button")
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-show-thread")
      // The thread scrolled to its end: the line above a single Show me, and three buttons (a screen capture: the
      // dialog's glass draws whole).
      if let last = E2EViewFrames.taggedView("report.thread.show.2.0", in: w) { last.scrollToVisible(last.bounds) }
      await ctx.sleep(0.3)
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-show-thread-end")
      if let top = E2EViewFrames.taggedView("report.thread.show.0.0", in: w) { top.scrollToVisible(top.bounds) }
      await ctx.sleep(0.2)

      // Show me on the switch: Settings at Pages & Links, the box on its row, the card the Dew team's.
      let settingsButton = try ctx.unwrap(E2EViewFrames.frame("report.thread.show.0.0", in: w), "Show me")
      await E2EInput.click(at: NSPoint(x: settingsButton.midX, y: settingsButton.midY), in: w)
      try await ctx.waitUntil("Settings at Pages & Links", timeout: 3) {
        if case .accountPreferences(.pagesAndLinks)? = env.modals.modal { return true } else { return false }
      }
      try await ctx.waitUntil("the box on the switch", timeout: 5) { GuidePlayer.shared.pointedAt?.id == "settings.preview-links" }
      ctx.expectEqual(GuidePlayer.shared.look.byline, "Dew team", "the card is the Dew team's")
      ctx.expectEqual(GuidePlayer.shared.cardNote, "Turn this on to see a link's address when you hover it.", "the team's note")
      await ctx.sleep(0.6)
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-show-settings-card")
      // The person flips it: a click on the row's switch.
      @MainActor func firstSwitch(in view: NSView) -> NSSwitch? {
        if let s = view as? NSSwitch { return s }
        for sub in view.subviews { if let s = firstSwitch(in: sub) { return s } }
        return nil
      }
      // The anchor is a probe placed in the row (`ViewAnchors.anchor`): the row is its superview.
      let row = try ctx.unwrap(E2EViewFrames.taggedView("settings.preview-links", in: w)?.superview, "the switch's row")
      let toggle = try ctx.unwrap(firstSwitch(in: row), "the switch")
      let at = toggle.convert(toggle.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: at.midX, y: at.midY), in: w)
      try await ctx.waitUntil("its ✓ once the switch is on", timeout: 3) { GuidePlayer.shared.stepDone }
      ctx.expectEqual(DewSettings.setting("preview-links")?.get(env), "true", "the click turned it on")
      await ctx.sleep(0.3)
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-show-settings-done")
      try await ctx.waitUntil("then the card goes", timeout: 6) { !GuidePlayer.shared.isPlaying }
      env.modals.dismiss()

      // New workspace, in a hidden sidebar: it shows while the box is on it, and hides again after.
      app.layout.showLeftPanel = false
      try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !app.layout.sidebarVisible }
      try await openThread()
      let sidebarButton = try ctx.unwrap(E2EViewFrames.frame("report.thread.show.0.1", in: w), "Show me: New workspace")
      await E2EInput.click(at: NSPoint(x: sidebarButton.midX, y: sidebarButton.midY), in: w)
      try await ctx.waitUntil("the box on New workspace", timeout: 5) { GuidePlayer.shared.pointedAt?.id == "sidebar.newWorkspace" }
      ctx.expect(env.modals.modal == nil, "Your reports closed")
      ctx.expect(app.layout.guideHoldsSidebar && app.layout.sidebarVisible, "the hidden sidebar shows while the box is on it")
      await ctx.sleep(0.6)
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-show-sidebar")
      GuidePlayer.shared.end()
      try await ctx.waitUntil("the sidebar hidden again", timeout: 3) { !app.layout.guideHoldsSidebar && !app.layout.sidebarVisible }
    }

    s.test("reports: a report marked fixed in a later build says Fixed in that version and that it arrives with the next update; What's new for that build opens with Fixed what you reported",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "fixed@example.com", name: "Fixed")
      ctx.onCleanup {
        env.modals.dismiss()
        app.cards.topList.dismiss()
      }

      // Sent from build 43; the Dew team marks it fixed in 44 (0.0.41), with what the fix is.
      let sent = try await backend.reports.send(DewReportSubmission(kind: .problem, text: "Pages go blank after my Mac wakes from sleep.",
                                                                    app: .init(version: "0.0.40 (43)", build: 43), mac: ReportDetails.current().mac))
      try await E2EDew.mock(ctx, "POST", "/__mock/report-status", body: [
        "code": sent.code, "status": "fixed", "fixedInBuild": 44, "fixedInVersion": "0.0.41",
        "fixedNote": "Pages stay put after waking from sleep",
      ])
      await backend.reports.refresh()
      let fixed = try ctx.unwrap(backend.reports.reports.first, "the report")
      ctx.expectEqual(fixed.statusTitle(currentBuild: 43), "Fixed in 0.0.41", "the version it's fixed in")
      ctx.expectEqual(fixed.statusDetail(currentBuild: 43), "It arrives with your next update.", "not yet in this app")
      env.modals.present(.reports(code: sent.code))
      await ctx.sleep(0.8)
      ctx.capture(w, "reports-fixed-in-next-update")
      env.modals.dismiss()

      // The update to 44 (a relaunch: the toast from build 43 isn't there any more): What's new opens with it.
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      app.modals.present(.whatsNew(WhatsNewCard(version: "0.0.41", build: 44,
                                                releases: [.init(build: 44, version: "0.0.41", notes: ["Split view keeps both pages' zoom"])],
                                                fromVersion: "0.0.40", fixesAfter: 43, fixesThrough: 44, afterUpdate: true)))
      try await ctx.waitUntil("Fixed what you reported", timeout: 5) { E2EViewFrames.frame("whatsNew.fixed", in: w) != nil }
      await ctx.sleep(0.4)
      ctx.capture(w, "whats-new-fixed-what-you-reported")
      ctx.expect(E2EViewFrames.frame("whatsNew.added", in: w) == nil, "no ideas among them")
    }

    s.test("what's new: the notes area is one fixed height on the update and on Earlier updates, for a short update and a long one, and fits a heading over three two-line notes",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      ctx.onCleanup { app.modals.remove(id: "whatsNew") }
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      let twoLines = ["Split view keeps both pages' zoom when you switch workspaces and back again",
                      "Quick Search finds open pages in every workspace, and the pages you closed today too",
                      "Drag the divider between split pages to resize them, or double-click it to even them out",
                      "The side panel always stays inside the window, even after you move it to another display",
                      "Pages you pin keep their place after a relaunch, in the order you left them in the sidebar"]
      let earlier = (1...6).map { n in WhatsNewHistory.Release(build: 20 - n, version: "0.0.\(20 - n)", notes: Array(twoLines.prefix(2))) }
      let fixed = WhatsNewModalView.notesHeight
      @MainActor func height(_ id: String) -> CGFloat { E2EViewFrames.frame(id, in: w)?.height ?? 0 }
      @MainActor func present(_ releases: [WhatsNewHistory.Release], earlier: [WhatsNewHistory.Release] = []) async throws {
        app.modals.remove(id: "whatsNew")
        try await ctx.waitUntil("no card", timeout: 5) { E2EViewFrames.frame("whatsNew.notes", in: w) == nil }
        app.modals.present(.whatsNew(WhatsNewCard(version: "0.0.20", build: 20, releases: releases, earlier: earlier,
                                                  fromVersion: "0.0.19", fixesAfter: 19, fixesThrough: 20, afterUpdate: true)))
        try await ctx.waitUntil("the card's notes", timeout: 5) { E2EViewFrames.frame("whatsNew.list", in: w) != nil }
        await ctx.sleep(0.3)
      }
      @MainActor func click(_ title: String) async throws {
        let button = try await ctx.visibleControl("promptModal.button.\(title)", in: w, title)
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        await ctx.sleep(0.3)
      }

      // The fixed height is a release heading over three two-line notes as drawn (a skipped release gets its heading).
      try await present([.init(build: 19, version: "0.0.19", notes: Array(twoLines.prefix(3)))])
      ctx.expect(abs(height("whatsNew.list") - fixed) <= 2, "the notes area (\(fixed)) fits a heading and three two-line notes (\(height("whatsNew.list")))")

      // A one-line update and a five-note one: the same height on the update, on Earlier updates and back.
      for (what, notes) in [("one line", ["Pages load faster"]), ("five two-line notes", twoLines)] {
        try await present([.init(build: 20, version: "0.0.20", notes: notes)], earlier: earlier)
        ctx.expect(abs(height("whatsNew.notes") - fixed) < 1, "\(what): the update's notes are \(fixed) (\(height("whatsNew.notes")))")
        try await click("Earlier updates")
        ctx.expect(abs(height("whatsNew.notes") - fixed) < 1, "\(what): Earlier updates' notes are \(fixed) (\(height("whatsNew.notes")))")
        let notesArea = try ctx.unwrap(E2EViewFrames.frame("whatsNew.notes", in: w), "the notes")
        let back = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.Back", in: w), "Back")
        ctx.expect(back.maxY < notesArea.minY && back.minY >= 0 && back.minX >= notesArea.minX,
                   "\(what): Back under the notes, inside the card and the window")
        if notes.count == 1 { ctx.capture(w, "whats-new-earlier-updates-fixed-height") }
        try await click("Back")
        ctx.expect(abs(height("whatsNew.notes") - fixed) < 1, "\(what): back on the update, \(fixed) (\(height("whatsNew.notes")))")
      }
    }

    s.test("main-thread freezes: holding the main thread 400 ms records one freeze, with where it was held and the key press that waited; 150 ms records none; the record is in the flight recorder, the journal and a problem report's freezes.txt; past six an hour freezes are counted, not recorded",
           requires: [.shellDriver, .realEngine]) { ctx in
      _ = try await ctx.shell()
      let services = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.services, "services")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      try ctx.require(FlightRecorder.isEnabled, "the flight recorder is on")
      @MainActor func stats() -> [String: Any] { DewEngineBootstrap.mainFreezes(services.engine) }
      @MainActor func count(_ key: String) -> Int { (stats()[key] as? Int) ?? 0 }
      try ctx.require((stats()["installed"] as? Bool) == true, "the recorder is installed with the engine's pump")
      DewEngineBootstrap.resetMainFreezeBudgetForTesting()
      await ctx.sleep(1.5)  // the launch's own freezes are recorded by now
      let recordedBefore = count("recorded")
      let kept = services.flightRecorder.freezes.count
      let journalBefore = FlightJournal.shared.events().filter { $0.kind == .freeze }.count
      func held(_ freeze: MainFreeze) -> Bool { freeze.lines.contains { $0.contains("usleep") } }
      @MainActor func tally() -> String {
        ["freezes", "recorded", "notRecorded", "watcherTicks", "watcherParks"].map { "\($0) \(count($0))" }.joined(separator: ", ")
          + "; lengths \(stats()["freezeLengths"] ?? "?"); symbol lookups \(lookups())"
      }
      /// Naming the records' frames (dladdr, waited for a second): how many, missed, busy, the last and longest in ms.
      @MainActor func lookups() -> String {
        guard let l = stats()["symbolLookups"] as? [String: Any] else { return "?" }
        return ["count", "missed", "busy", "lastMs", "longestMs"].map { "\($0) \(l[$0] ?? "?")" }.joined(separator: ", ")
      }
      ctx.log("before the holds: \(tally())")
      // What was recorded after the holds: a record of about 400 ms without "usleep" was named too late ("no symbol
      // names", the lookups' times say how late), or sampled too late ("no samples"); none at all, with freezes up and
      // recorded not, was seen too late.
      ctx.onCleanup {
        ctx.log("after the holds: \(tally())")
        for freeze in services.flightRecorder.freezes.dropFirst(kept) {
          let notes = freeze.lines.filter { $0.contains("no symbol names") || $0.contains("no samples") }
          ctx.log("record \(Int(freeze.ms)) ms: \(freeze.lines.prefix(2).joined(separator: " | ")) \(notes)")
        }
      }

      // A key press (F19: nothing in Dew takes it) made now, so it queues behind the hold and waits for it.
      let f19 = String(Character(UnicodeScalar(NSF19FunctionKey)!))
      let key = try ctx.unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                                characters: f19, charactersIgnoringModifiers: f19, isARepeat: false,
                                                keyCode: 80), "a key event")
      NSApp.postEvent(key, atStart: false)
      usleep(400_000)
      await ctx.sleep(1)
      usleep(150_000)
      try await ctx.waitUntil("the 400 ms hold is recorded", timeout: 15) {
        services.flightRecorder.freezes.dropFirst(kept).contains(where: held)
      }
      await ctx.sleep(1.5)  // time for a second record, if the 150 ms hold made one
      let ours = services.flightRecorder.freezes.dropFirst(kept).filter(held)
      ctx.expectEqual(ours.count, 1, "one record for the two holds: the 400 ms one")
      let freeze = try ctx.unwrap(ours.first, "the record")
      ctx.metric("main_freeze.recorded_length", freeze.ms)
      if let l = stats()["symbolLookups"] as? [String: Any], let ms = l["lastMs"] as? Double {
        ctx.metric("main_freeze.symbol_lookup", ms)   // naming the hold's frames, waited for at most 1000 ms
      }
      ctx.expect(freeze.ms >= 395 && freeze.ms < 700, "about 400 ms long", "\(freeze.ms) ms")
      let text = freeze.lines.joined(separator: "\n")
      ctx.log(text)
      let samples = freeze.lines.first.flatMap { line in
        line.range(of: #"(\d+) samples"#, options: .regularExpression).map { Int(line[$0].split(separator: " ")[0]) ?? 0 }
      } ?? 0
      ctx.metric("main_freeze.samples", Double(samples), unit: "count")
      ctx.expect(samples >= 4, "sampled while it lasted (every 20 ms from 250 ms in: about 8)", "\(samples)")
      ctx.expect(text.contains("1 key press waited"), "the key press made during it waited for it", freeze.lines.first(where: { $0.hasPrefix("input:") }))
      ctx.expect(text.contains("images: ") && text.range(of: #"[0-9A-F]{8}-[0-9A-F]{4}-"#, options: .regularExpression) != nil,
                 "the images' UUIDs, to name frames from a build's dSYMs")
      ctx.expect(!text.contains("/Users/"), "image names, no folders")
      ctx.expect(FlightJournal.shared.events().filter { $0.kind == .freeze }.count > journalBefore, "a Dew froze line in the journal")
      ctx.expect(count("recorded") > recordedBefore, "the engine counts it")
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let status = await DewCommands(appDelegate: delegate).handle(DewRequest(argv: ["status"], cwd: NSTemporaryDirectory(), json: true))
      let statusFreezes = (try? JSONSerialization.jsonObject(with: Data(status.stdout.utf8)) as? [String: Any])?["mainFreezes"] as? [String: Any]
      ctx.expect((statusFreezes?["lastRecord"] as? [String: Any])?["at"] is String && statusFreezes?["since"] is String,
                 "dew status --json still answers with a freeze recorded, its times as text", String(status.stdout.prefix(200)))

      // Every problem report (not only Dew is slow right now) carries it, with Dew's health.
      let bundle = ReportBundle()
      let loading = Task { await bundle.load(env.diagnostics, slow: false) }
      ctx.onCleanup { loading.cancel() }
      try await ctx.waitUntil("the report's freezes", timeout: 30) { bundle.freezesFile != nil }
      let file = bundle.attachments(crash: nil, includeCrash: false).first { $0.name == "freezes.txt" }
      ctx.expect(file?.text?.contains("usleep") == true, "freezes.txt in the report holds the record")
      ctx.expect(file?.text?.contains("Since Dew started") == true && file?.text?.contains("\n  key presses ") == true,
                 "and starts with the totals: freezes by length, and how late key presses reached the main thread",
                 file?.text.map { String($0.prefix(600)) })
      let label = bundle.healthLabel ?? ""
      // With health samples (a launch records them after a few minutes, or an earlier test does) the label names its
      // window, "last 2 hours": only what it lists, after the colon, must carry no count.
      let listed = label.split(separator: ":", maxSplits: 1).last.map(String.init) ?? label
      ctx.expect((label.hasSuffix(", and freezes") || label == "Dew's health: freezes and how late keys reached Dew")
                 && listed.rangeOfCharacter(from: .decimalDigits) == nil,
                 "the health row names it (with or without health samples yet), with no count", label)
      bundle.includeHealth = false
      ctx.expect(!bundle.attachments(crash: nil, includeCrash: false).contains { $0.name == "freezes.txt" },
                 "unticking Dew's health leaves it out")

      // The hourly limit: seven 400 ms holds after a fresh hour make six records; the seventh is counted. (400 ms, as
      // above: a hold just past 250 ms can end before a late watcher looks on a loaded Mac, and is then counted only
      // in the totals.)
      DewEngineBootstrap.resetMainFreezeBudgetForTesting()
      await ctx.sleep(0.5)
      let recorded = count("recorded")
      let notRecorded = count("notRecorded")
      @MainActor func counts() -> String {
        ["freezes", "recorded", "notRecorded", "nestedWaits"].map { "\($0) \(count($0))" }.joined(separator: ", ")
          + "; lengths \(stats()["freezeLengths"] ?? "?")"
      }
      ctx.log("before the seven holds: \(counts())")
      for _ in 0..<7 {
        usleep(400_000)
        await ctx.sleep(0.6)
      }
      ctx.onCleanup { ctx.log("after the seven holds: \(counts())") }
      try await ctx.waitUntil("six recorded", timeout: 10) { count("recorded") - recorded >= 6 }
      try await ctx.waitUntil("the seventh counted", timeout: 10) { count("notRecorded") > notRecorded }
      ctx.expectEqual(count("recorded") - recorded, 6, "six an hour, no more")
    }

    s.test("main-thread freezes: what the recorder costs while nothing freezes (checkpoints, watcher checks and parks over 10 s idle, and 10 s with a page scrolling)",
           requires: [.shellDriver, .realEngine]) { ctx in
      _ = try await ctx.shell()
      let services = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.services, "services")
      @MainActor func stats() -> [String: Any] { DewEngineBootstrap.mainFreezes(services.engine) }
      @MainActor func count(_ key: String) -> Double { (stats()[key] as? NSNumber)?.doubleValue ?? 0 }
      await ctx.sleep(2)
      @MainActor func measure(_ name: String, during: () async -> Void) async {
        let (c0, t0, p0) = (count("checkpoints"), count("watcherTicks"), count("watcherParks"))
        let cpu0 = count("watcherCPUMs")
        let start = Date()
        await during()
        let elapsed = Date().timeIntervalSince(start)
        ctx.metric("main_freeze.\(name).checkpoints_per_s", (count("checkpoints") - c0) / elapsed, unit: "count")
        ctx.metric("main_freeze.\(name).watcher_wakes_per_s", (count("watcherTicks") - t0) / elapsed, unit: "count")
        ctx.metric("main_freeze.\(name).parks", count("watcherParks") - p0, unit: "count")
        ctx.metric("main_freeze.\(name).watcher_cpu_us_per_s", (count("watcherCPUMs") - cpu0) * 1000 / elapsed, unit: "us")
        ctx.log("\(name): \(Int(count("freezes"))) freezes so far")
      }
      await measure("idle") { await ctx.sleep(10) }
      // Scroll events through sendEvent: each one's delay is measured on the way in.
      await measure("scrolling") {
        for i in 0..<200 {
          if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(i % 40 < 20 ? -12 : 12), wheel2: 0, wheel3: 0),
             let event = NSEvent(cgEvent: e) {
            NSApp.postEvent(event, atStart: false)
          }
          await ctx.sleep(0.05)
        }
      }
      ctx.expect(true, "measured")
    }

    s.test("reports: Dew is slow right now samples Dew, then the send sheet offers it with Dew's health (a chart), recent problems and the log, ticked; Send carries what's ticked, redacted",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let services = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.services, "services")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "slow@example.com", name: "Slow")
      ctx.onCleanup {
        backend.reports.drafts = [:]
        env.modals.dismiss()
      }

      // Two samples (the second has rates), a page that stopped responding, and a log line naming an address and the home folder.
      await services.recordHealth()
      await ctx.sleep(1)
      await services.recordHealth()
      FlightJournal.shared.note(.pageNotResponding, site: "stuck.example.com")
      Logger(subsystem: "com.dewbrowser.macos", category: "e2e")
        .notice("e2e reports: loaded \("https://secret.example.com/inbox?token=1", privacy: .public) from \(NSHomeDirectory(), privacy: .public)")

      backend.reports.drafts[.problem] = "Everything stutters when I switch workspaces."
      // A main-thread freeze as the engine records one (its lines name an address only as a test can).
      services.flightRecorder.add(MainFreeze(time: Date(), ms: 412, lines: [
        "main thread held 0.41 s (seen at 0.25 s, 8 samples)", "e2e freeze: https://secret.example.com/inbox?token=1",
      ]))
      env.run(.reportSlow)
      try await ctx.waitUntil("the sheet watches Dew", timeout: 5) { E2EViewFrames.frame("report.slowCapturing", in: w) != nil }
      try await ctx.waitUntil("Dew's samples, ticked", timeout: 45) { E2EViewFrames.frame("report.includeSlow", in: w) != nil }
      let rows = ["report.includeHealth", "report.includeProblems", "report.includeLog"]
      do {
        try await ctx.waitUntil("health, problems and the log", timeout: 30) { rows.allSatisfy { E2EViewFrames.frame($0, in: w) != nil } }
      } catch {
        ctx.capture(w, "reports-send-sheet-health-missing")
        throw error
      }
      await ctx.sleep(0.6)
      ctx.capture(w, "reports-send-sheet-health")

      // Recent problems unticked: it stays on the Mac.
      let problems = try ctx.unwrap(E2EViewFrames.frame("report.includeProblems", in: w), "Recent problems")
      await E2EInput.click(at: NSPoint(x: problems.minX + 7, y: problems.midY), in: w)
      await ctx.sleep(0.3)
      let send = try ctx.unwrap(E2EViewFrames.frame("report.send", in: w), "Send")
      await E2EInput.click(at: NSPoint(x: send.midX, y: send.midY), in: w)
      try await ctx.waitUntil("the report reached the server", timeout: 10) {
        (try? await E2EDew.mock(ctx, "GET", "/__mock/reports"))?.array?.count == 1
      }
      let sent = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.first, "the sent report")
      let files = sent["attachments"].array ?? []
      let kinds = files.compactMap { $0["kind"].string }
      ctx.expect(kinds.contains("health"), "Dew's health went (\(kinds))")
      ctx.expect(kinds.contains("log"), "the log went")
      ctx.expect(kinds.contains("sample"), "Dew's samples went")
      let freezes = files.first { $0["name"].string == "freezes.txt" }?["text"].string ?? ""
      ctx.expect(freezes.contains("main thread held 0.41 s"), "the main-thread freezes went with Dew's health", String(freezes.prefix(300)))
      ctx.expect(freezes.contains("https://secret.example.com") && !freezes.contains("token=1"), "redacted: the address a site")
      ctx.expect(!kinds.contains("journal"), "unticked, recent problems stayed")
      let health = files.first { $0["kind"].string == "health" }?["text"].string ?? ""
      let samples = (try? JSONSerialization.jsonObject(with: Data(health.utf8)) as? [String: Any])?["samples"] as? [Any]
      ctx.expect((samples?.count ?? 0) >= 2, "the health file holds the samples (\(samples?.count ?? 0))", String(health.prefix(400)) + " … " + String(health.suffix(200)))
      let log = files.first { $0["kind"].string == "log" }?["text"].string ?? ""
      ctx.expect(log.contains("e2e reports: loaded https://secret.example.com from ~"), "the log line, its address a site and the home folder ~")
      ctx.expect(!log.contains("token=1") && !log.contains(NSHomeDirectory()), "nothing more of either")
      let sample = files.first { $0["kind"].string == "sample" && $0["name"].string != "freezes.txt" }?["text"].string ?? ""
      ctx.expect(sample.contains("Call graph"), "a sample of Dew")
      ctx.expect(!sample.contains(NSHomeDirectory()), "the sample's paths lose the home folder")
      try await ctx.waitUntil("the sheet closes", timeout: 3) { env.modals.modal == nil }
    }

    s.test("reports: Send waits for Dew's log: while it's read Send says so and the report goes once it's in; past the wait it goes with a line saying the log wasn't ready; unticked meanwhile it goes at once without it",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "wait@example.com", name: "Wait")
      let real = env.diagnostics
      // The log as slow as macOS's first read can be, the rest as it is.
      let slow = SlowLogDiagnostics(base: try ctx.unwrap(real, "the app's diagnostics"), delay: 8)
      let wait = ReportBundle.logWait
      let scheme = app.preferences.colorScheme
      ctx.onCleanup {
        env.diagnostics = real
        ReportBundle.logWait = wait
        backend.reports.drafts = [:]
        env.modals.dismiss()
        app.colorScheme = scheme
      }
      env.diagnostics = slow
      app.colorScheme = .light
      // Earlier tests' toasts would cover Send in the screenshots.
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      Logger(subsystem: "com.dewbrowser.macos", category: "e2e").notice("e2e reports: a line for the log Send waited for")
      func sent() async -> [JSONValue] { (try? await E2EDew.mock(ctx, "GET", "/__mock/reports"))?.array ?? [] }

      backend.reports.drafts[.problem] = "The page went blank."
      env.run(.openFeedbackForm)
      try await ctx.waitUntil("the sheet, its log still being read", timeout: 5) { E2EViewFrames.frame("report.sendReady", in: w) != nil }
      await ctx.sleep(0.6)
      ctx.expect(E2EViewFrames.frame("report.includeLog", in: w) == nil, "the log's row isn't in yet")
      let send = try ctx.unwrap(E2EViewFrames.frame("report.send", in: w), "Send")
      await E2EInput.click(at: NSPoint(x: send.midX, y: send.midY), in: w)
      do {
        try await ctx.waitUntil("Send says it's reading the log", timeout: 2) { E2EViewFrames.frame("report.sendWaitsForLog", in: w) != nil }
      } catch {
        ctx.capture(w, "reports-send-waits-for-log-missing")
        // What the click landed on, and whether the window was key (an unanswered first click only makes it key).
        ctx.log("send click: window key \(w.isKeyWindow), app active \(NSApp.isActive)")
        for line in E2EAXDump.alphaChain(at: NSPoint(x: send.midX, y: send.midY), in: w) { ctx.log("under Send: \(line)") }
        if let view = UIAnchors.taggedView("report.send", in: w) {
          for line in E2EAXDump.frameChain(of: view, point: NSPoint(x: send.midX, y: send.midY)) { ctx.log("Send's chain: \(line)") }
        }
        throw error
      }
      await ctx.sleep(0.4)
      ctx.capture(w, "reports-send-waits-for-log-light")
      app.colorScheme = .dark
      await ctx.sleep(0.8)
      ctx.capture(w, "reports-send-waits-for-log-dark")
      app.colorScheme = .light
      ctx.expect(E2EViewFrames.frame("report.sendWaitsForLog", in: w) != nil, "still waiting after the screenshots")
      ctx.expectEqual(await sent().count, 0, "nothing goes while the log is read")
      try await ctx.waitUntil("the report went once the log was in", timeout: 25) { await sent().count == 1 }
      let first = try ctx.unwrap(await sent().first, "the report")
      let log = first["attachments"].array?.first { $0["kind"].string == "log" }?["text"].string ?? ""
      ctx.expect(log.contains("e2e reports: a line for the log Send waited for"), "it carries the log", String(log.suffix(300)))
      try await ctx.waitUntil("the sheet closes", timeout: 3) { env.modals.modal == nil }

      // A log that isn't in when the wait runs out: the report goes without it, and says so.
      ReportBundle.logWait = .seconds(2)
      slow.delay = 30
      backend.reports.drafts[.problem] = "Still blank."
      env.run(.openFeedbackForm)
      try await ctx.waitUntil("the sheet again", timeout: 5) { E2EViewFrames.frame("report.sendReady", in: w) != nil }
      await ctx.sleep(0.6)
      let again = try ctx.unwrap(E2EViewFrames.frame("report.send", in: w), "Send")
      await E2EInput.click(at: NSPoint(x: again.midX, y: again.midY), in: w)
      try await ctx.waitUntil("Send waits", timeout: 2) { E2EViewFrames.frame("report.sendWaitsForLog", in: w) != nil }
      try await ctx.waitUntil("the report went after the wait", timeout: 8) { await sent().count == 2 }
      let second = try ctx.unwrap(await sent().first { $0["text"].string == "Still blank." }, "the second report")
      let note = second["attachments"].array?.first { $0["kind"].string == "log" }?["text"].string
      ctx.expectEqual(note, ReportBundle.logNotReady(after: .seconds(2)), "its log file says the log wasn't ready")
      try await ctx.waitUntil("the sheet closes", timeout: 3) { env.modals.modal == nil }

      // Unticking the log while Send waits: the report goes now, without it.
      ReportBundle.logWait = .seconds(20)
      backend.reports.drafts[.problem] = "Blank without the log."
      env.run(.openFeedbackForm)
      try await ctx.waitUntil("the sheet a third time", timeout: 5) { E2EViewFrames.frame("report.sendReady", in: w) != nil }
      await ctx.sleep(0.6)
      let third = try ctx.unwrap(E2EViewFrames.frame("report.send", in: w), "Send")
      await E2EInput.click(at: NSPoint(x: third.midX, y: third.midY), in: w)
      try await ctx.waitUntil("Send waits again", timeout: 2) { E2EViewFrames.frame("report.sendWaitsForLog", in: w) != nil }
      let tick = try ctx.unwrap(E2EViewFrames.frame("report.includeLogReading", in: w), "the log's tick while it's read")
      await E2EInput.click(at: NSPoint(x: tick.minX + 8, y: tick.midY), in: w)
      try await ctx.waitUntil("the report went once the log was unticked", timeout: 4) { await sent().count == 3 }
      let unticked = try ctx.unwrap(await sent().first { $0["text"].string == "Blank without the log." }, "the third report")
      ctx.expect(unticked["attachments"].array?.contains { $0["kind"].string == "log" } == false, "it goes without the log")
      try await ctx.waitUntil("the sheet closes", timeout: 3) { env.modals.modal == nil }
    }

    s.test("reports: in a short window the send sheet stays inside it, the text field and Send in place, and Sent with it scrolls to its last row with a soft edge; a short list doesn't scroll",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let services = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.services, "services")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "short@example.com", name: "Short")
      let frame = w.frame
      let scheme = app.preferences.colorScheme
      ctx.onCleanup {
        backend.reports.drafts = [:]
        env.modals.dismiss()
        app.colorScheme = scheme
        w.setFrame(frame, display: true)
      }
      app.colorScheme = .light
      // As short as the window gets on a small screen with the Dock: the sheet's full height doesn't fit.
      w.setFrame(NSRect(x: frame.minX, y: frame.maxY - 620, width: frame.width, height: 620), display: true)
      await ctx.sleep(0.6)

      // A standard wide modal's buttons, for the send sheet's to match (screenshots side by side).
      env.modals.present(.modalAlert(ModalContent(title: "Archive this workspace?", icon: .symbol("archivebox.fill"),
                                                  text: "Its pages close. Archived workspaces brings it back.",
                                                  buttons: [ModalButton(title: "Archive", style: .mainAction) {},
                                                            ModalButton(title: "Cancel", style: .cancelAction) {}]), large: true))
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        ctx.capture(w, "modal-standard-buttons-\(scheme.rawValue)")
      }
      app.colorScheme = .light
      env.modals.dismiss()
      await ctx.sleep(0.5)

      await services.recordHealth()
      await ctx.sleep(1)
      await services.recordHealth()
      FlightJournal.shared.note(.pageNotResponding, site: "stuck.example.com")
      backend.reports.drafts[.problem] = "Everything stutters when I switch workspaces."
      env.run(.reportSlow)
      try await ctx.waitUntil("Dew's samples, ticked", timeout: 45) { E2EViewFrames.frame("report.includeSlow", in: w) != nil }
      let rows = ["report.includeSlow", "report.includeHealth", "report.includeProblems", "report.includeLog", "report.includeDumps",
                  "report.includePayloads", "report.includeCrash"]
      try await ctx.waitUntil("health, problems and the log", timeout: 30) {
        ["report.includeHealth", "report.includeProblems", "report.includeLog"].allSatisfy { E2EViewFrames.frame($0, in: w) != nil }
      }
      await ctx.sleep(0.8)

      let height = try ctx.unwrap(w.contentView?.bounds.height, "the window's height")
      let text = try ctx.unwrap(E2EViewFrames.frame("report.text", in: w), "the text field")
      let send = try ctx.unwrap(E2EViewFrames.frame("report.send", in: w), "Send")
      let list = try ctx.unwrap(E2EViewFrames.frame("report.sentScroll", in: w), "Sent with it")
      ctx.expect(list.height >= 110, "the list keeps the heading and about four rows (\(Int(list.height)) pt)")
      ctx.log("window \(Int(height)) pt; text \(Int(text.minY))–\(Int(text.maxY)), list \(Int(list.minY))–\(Int(list.maxY)), Send \(Int(send.minY))–\(Int(send.maxY))")
      ctx.expect(send.minY >= 12, "Send is inside the window, a margin above its bottom (\(Int(send.minY)) pt)")
      ctx.expect(text.maxY <= height - 12, "the text field is inside the window (\(Int(text.maxY)) of \(Int(height)) pt)")
      ctx.expect(text.minY > list.maxY && list.minY > send.maxY, "the text field above the list, Send below it")
      // As much room under Send as a standard modal's buttons get (35 pt), not the 20 pt more an empty button row added.
      let sheet = try ctx.unwrap(E2EViewFrames.frame("report.sheet", in: w), "the sheet")
      ctx.expect(abs(send.minY - sheet.minY - 35) < 1.5, "35 pt under Send (\(Int(send.minY - sheet.minY)) pt)")
      if let cancel = E2EViewFrames.frame("report.cancel", in: w) {
        ctx.expect(cancel.minX - send.maxX < 12, "Cancel beside Send, as in other modals (\(Int(cancel.minX - send.maxX)) pt apart)")
      }
      // The last row shown in the list: the lowest (window coordinates grow upward).
      let present = rows.compactMap { id in E2EViewFrames.frame(id, in: w).map { (id, $0) } }
      let last = try ctx.unwrap(present.min { $0.1.minY < $1.1.minY }, "a row")
      ctx.expect(last.1.minY < list.minY, "the list is cut: \(last.0) starts below it (\(Int(last.1.minY)) < \(Int(list.minY)))")
      let content = try ctx.unwrap(E2EViewFrames.frame("report.sent", in: w), "the rows")
      ctx.expect(content.height > list.height + 20, "the rows are taller than the list (\(Int(content.height)) in \(Int(list.height)) pt): it scrolls")
      // Which edges fade, as drawn: the markers sit on the faded edges inside the list.
      @MainActor func fades() -> (above: Bool, below: Bool) {
        (E2EViewFrames.frame("report.sentScroll.fadeAbove", in: w) != nil, E2EViewFrames.frame("report.sentScroll.fadeBelow", in: w) != nil)
      }
      @MainActor func scroll(_ dy: CGFloat, times: Int) async {
        for _ in 0..<times {
          E2EInput.scroll(dy: dy, at: NSPoint(x: list.midX, y: list.midY), in: w)
          await ctx.sleep(0.15)
        }
        await ctx.sleep(0.6)
      }
      ctx.expect(fades() == (false, true), "at the top, the bottom edge fades (more below) and the top doesn't", "\(fades())")
      // Scroll bars always shown (System Settings, or a mouse): the system's scroller, not the drawn thumb.
      let overlay = NSScroller.preferredScrollerStyle == .overlay
      let thumb = E2EViewFrames.frame("report.sentScroll.indicator", in: w)
      if overlay {
        ctx.expect(thumb.map { $0.height < list.height && abs($0.maxY - list.maxY) < 1.5 } ?? false,
                   "a scroll thumb shows, at the top of the list and shorter than it", "\(String(describing: thumb)) in \(list)")
      } else {
        ctx.expect(thumb == nil, "always-shown scroll bars: no drawn thumb")
      }
      if let below = E2EViewFrames.frame("report.sentScroll.fadeBelow", in: w) {
        ctx.expect(abs(below.minY - list.minY) < 1 && below.height >= 30, "the fade is the list's bottom \(Int(below.height)) pt")
      }
      ctx.capture(w, "reports-send-sheet-short-top-light")

      // Partway: both edges fade.
      await scroll(-40, times: 1)
      ctx.expect(fades() == (true, true), "partway, both edges fade", "\(fades())")
      ctx.capture(w, "reports-send-sheet-short-middle-light")

      // Scrolled to the end: the last row whole, inside the list, and the text field and Send where they were.
      await scroll(-120, times: 6)
      ctx.expect(fades() == (true, false), "at the end, the top edge fades (more above) and the bottom doesn't", "\(fades())")
      if overlay {
        let thumbEnd = E2EViewFrames.frame("report.sentScroll.indicator", in: w)
        ctx.expect(thumbEnd.map { abs($0.minY - list.minY) < 1.5 } ?? false, "the thumb is at the bottom of the list",
                   "\(String(describing: thumbEnd)) in \(list)")
      }
      let lastFrame = try ctx.unwrap(E2EViewFrames.frame(last.0, in: w), last.0)
      let lastVisible = E2EViewFrames.visibleFrame(last.0, in: w)
      ctx.expect(lastVisible.map { abs($0.height - lastFrame.height) < 1 } ?? false,
                 "\(last.0) scrolled fully into view", "\(String(describing: lastVisible)) of \(lastFrame)")
      ctx.expectEqual(E2EViewFrames.frame("report.send", in: w)?.minY, send.minY, "Send stays put")
      ctx.expectEqual(E2EViewFrames.frame("report.text", in: w)?.maxY, text.maxY, "the text field stays put")
      ctx.capture(w, "reports-send-sheet-short-bottom-light")
      app.colorScheme = .dark
      await ctx.sleep(0.8)
      ctx.capture(w, "reports-send-sheet-short-bottom-dark")
      await scroll(40, times: 1)
      ctx.capture(w, "reports-send-sheet-short-middle-dark")
      await scroll(120, times: 6)
      ctx.expect(fades() == (false, true), "back at the top, only the bottom fades", "\(fades())")
      ctx.capture(w, "reports-send-sheet-short-top-dark")
      app.colorScheme = .light
      env.modals.dismiss()
      await ctx.sleep(0.5)

      // An idea: two rows, no scrolling, the sheet its own height.
      env.run(.suggestIdea)
      try await ctx.waitUntil("the idea sheet", timeout: 5) { E2EViewFrames.frame("report.sentScroll", in: w) != nil }
      await ctx.sleep(0.6)
      let ideaList = try ctx.unwrap(E2EViewFrames.frame("report.sentScroll", in: w), "the idea's list")
      ctx.expect(ideaList.height < 90, "the idea's list is as tall as its two rows (\(Int(ideaList.height)) pt)")
      // No edge fade on a list that doesn't scroll: its last row is drawn whole (the fade masks it, so look at the pixels:
      // the row's frame is inside the list either way).
      let ideaContent = try ctx.unwrap(E2EViewFrames.frame("report.sent", in: w), "the idea's rows")
      ctx.expect(abs(ideaContent.height - ideaList.height) < 1, "the list holds its rows exactly (\(Int(ideaContent.height)) of \(Int(ideaList.height)) pt)")
      ctx.expect(fades() == (false, false), "an idea's list doesn't fade", "\(fades())")
      ctx.expect(E2EViewFrames.frame("report.sentScroll.indicator", in: w) == nil, "and shows no scroll thumb")
      ctx.capture(w, "reports-idea-sheet-short-light")
    }
  }
}

/// The app's diagnostics with the log read made slow (E2E: Send's wait for it).
@MainActor
private final class SlowLogDiagnostics: ReportDiagnosticsSource {
  let base: any ReportDiagnosticsSource
  var delay: TimeInterval

  init(base: any ReportDiagnosticsSource, delay: TimeInterval) {
    self.base = base
    self.delay = delay
  }

  func healthSamples(since: Date) -> [HealthSample] { base.healthSamples(since: since) }
  func journalEvents(since: Date) -> [JournalEvent] { base.journalEvents(since: since) }
  func freezes(since: Date) -> [MainFreeze] { base.freezes(since: since) }
  func freezeTotals() -> MainFreezeTotals? { base.freezeTotals() }
  func logText(since: Date, limit: Int) async -> String {
    try? await Task.sleep(for: .seconds(delay))
    return await base.logText(since: since, limit: limit)
  }
  func helperCrashDumps(since: Date) -> [URL] { base.helperCrashDumps(since: since) }
  func metricKitPayloads(since: Date) -> [URL] { base.metricKitPayloads(since: since) }
  func captureSlow() async -> [DewReportAttachment] { await base.captureSlow() }
}
