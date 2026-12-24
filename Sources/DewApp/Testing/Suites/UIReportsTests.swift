#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import ImageIO
import OSLog
import UniformTypeIdentifiers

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
      // The card slides in: click once it's still.
      try await self.taggedAtRest(ctx, "sidebar.crashNote.reportIt", "crash note card settled", in: w)
      let reportIt = try ctx.unwrap(E2EViewFrames.frame("sidebar.crashNote.reportIt", in: w), "Report it")
      await E2EInput.click(at: NSPoint(x: reportIt.midX, y: reportIt.midY), in: w)
      try await ctx.waitUntil("the send sheet", timeout: 3) {
        if case .report(let request)? = env.modals.modal { return request.fromCrashNote } else { return false }
      }
      try await ctx.waitUntil("its crash report, ticked", timeout: 5) { E2EViewFrames.frame("report.includeCrash", in: w) != nil }
      try await self.windowAtRest(ctx, "send sheet settled", in: w)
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
      try await self.windowAtRest(ctx, "help modal settled", in: w)
      ctx.capture(w, "reports-help")
      app.colorScheme = .light
      env.modals.present(.reports(code: nil))
      try await ctx.waitUntil("the report in the list", timeout: 5) { E2EViewFrames.frame("reports.row.\(code)", in: w) != nil }
      try await self.waitAppearance(ctx, in: w, dark: false)
      ctx.capture(w, "reports-list")
      app.colorScheme = .dark
      try await self.waitAppearance(ctx, in: w, dark: true)
      ctx.capture(w, "reports-list-dark")
      app.colorScheme = .light
      try await self.waitAppearance(ctx, in: w, dark: false)
      let row = try ctx.unwrap(E2EViewFrames.frame("reports.row.\(code)", in: w), "the row")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("read: no longer unread", timeout: 5) { backend.reports.unread == 0 }
      try await self.windowAtRest(ctx, "reports thread light settled", in: w)
      ctx.capture(w, "reports-thread")
      app.colorScheme = .dark
      try await self.waitAppearance(ctx, in: w, dark: true)
      ctx.capture(w, "reports-thread-dark")
      app.colorScheme = .light
      let state = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.first, "the report")
      ctx.expectEqual(state["unread"].bool, false, "the server knows it was seen")
    }

    s.test("reports: a Dew team reply's Update Dew sits beside Show me and runs Check for updates (a copy that doesn't update itself says so); on a report fixed in a build this app has, a line says no update is needed in its place, by build",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "update@example.com", name: "Update")
      let scheme = app.colorScheme
      ctx.onCleanup { env.modals.dismiss(); app.colorScheme = scheme }
      app.colorScheme = .light
      // The thread compares builds, as its "arrives with your next update" does (a local build is 0).
      let build = try ctx.unwrap(AppVersion.build(), "this app's build")
      let details = ReportDetails.current()

      @MainActor func report(_ text: String, fixedIn: Int?, show: [[String: String]]) async throws -> String {
        let sent = try await backend.reports.send(DewReportSubmission(kind: .problem, text: text, app: details.app, mac: details.mac))
        if let fixedIn {
          try await E2EDew.mock(ctx, "POST", "/__mock/report-status", body: ["code": sent.code, "status": "fixed", "fixedInBuild": fixedIn, "fixedInVersion": "0.0.41"])
        }
        try await E2EDew.mock(ctx, "POST", "/__mock/report-reply", body: [
          "code": sent.code, "text": "Update with Dew › Check for updates, then turn on Show a link's address on hover in Settings › Pages & Links.",
          "show": show,
        ])
        return sent.code
      }
      let both = [["anchor": ReportShow.updateID], ["anchor": "settings.preview-links", "label": "Link address"]]
      let open = try await report("Links don't show their address when I hover them.", fixedIn: nil, show: both)
      let behind = try await report("Pages go blank after my Mac wakes from sleep.", fixedIn: build + 1, show: [["anchor": ReportShow.updateID]])
      let current = try await report("The sidebar jumps when I close a page.", fixedIn: build, show: both)
      await backend.reports.refresh()

      @MainActor func thread(_ code: String, ready id: String) async throws {
        // The thread before can have the same button: gone first.
        env.modals.dismiss()
        try await ctx.waitUntil("the thread before gone", timeout: 3) { E2EViewFrames.taggedView(id, in: w) == nil }
        env.modals.present(.reports(code: code))
        try await ctx.waitUntil("the thread's buttons", timeout: 5) { E2EViewFrames.taggedView(id, in: w) != nil }
        try await self.windowAtRest(ctx, "report thread settled", in: w)
      }
      @MainActor func button(_ id: String) throws -> PromptCard.ActionButton {
        try ctx.unwrap(E2EViewFrames.taggedView(id, in: w)?.superview as? PromptCard.ActionButton, id)
      }

      // Not fixed: Update Dew (its own words, not "Show me" or the control's name) beside the Show me, side by side.
      try await thread(open, ready: "report.thread.show.0.1")
      ctx.expectEqual(try button("report.thread.show.0.0").accessibilityLabel(), "Update Dew", "Update Dew says so")
      ctx.expectEqual(try button("report.thread.show.0.1").accessibilityLabel(), "Link address", "the Show me beside it")
      ctx.expect(E2EViewFrames.taggedView("report.thread.show.0.line", in: w) == nil, "no line")
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-update-dew-not-fixed")

      // Fixed in a build after this one: Update Dew, as the header says it arrives with the next update.
      try await thread(behind, ready: "report.thread.show.0.0")
      ctx.expectEqual(try button("report.thread.show.0.0").accessibilityLabel(), "Update Dew", "behind the fix: Update Dew")
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-update-dew-behind-fix")

      // Fixed in this build: no Update Dew; the line says why, above the Show me that stays.
      try await thread(current, ready: "report.thread.show.0.0")
      ctx.expectEqual(try button("report.thread.show.0.0").accessibilityLabel(), "Link address", "only the Show me")
      ctx.expect(E2EViewFrames.taggedView("report.thread.show.0.1", in: w) == nil, "no Update Dew")
      let line = try ctx.unwrap(E2EViewFrames.taggedView("report.thread.show.0.line", in: w)?.superview, "the line in its place")
      ctx.expectEqual((line as? NSTextField)?.stringValue, "No update needed: this version has the fix", "what the line says")
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-update-dew-has-fix")

      // Pressing Update Dew closes Your reports and runs Check for updates: a test run has no updater, so the toast a
      // copy that doesn't update itself shows.
      try await thread(open, ready: "report.thread.show.0.1")
      let update = try ctx.unwrap(E2EViewFrames.frame("report.thread.show.0.0", in: w), "Update Dew")
      await E2EInput.click(at: NSPoint(x: update.midX, y: update.midY), in: w)
      try await ctx.waitUntil("Your reports closes", timeout: 3) { env.modals.modal == nil }
      try await ctx.waitUntil("Updates are off", timeout: 3) { app.toasts.visibleToasts.contains { $0.title == "Updates are off" } }
      try await self.windowAtRest(ctx, "updates-off toast settled", in: w)
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-update-dew-pressed-no-updater")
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
        try await self.windowAtRest(ctx, "report thread settled", in: w)
      }
      try await openThread()
      // Design rule K3: each reply's buttons side by side at one width (128 pt at least), at the row's trailing end,
      // their titles whole.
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
      try await self.windowAtRest(ctx, "thread scrolled to end", in: w)
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-show-thread-end")
      if let top = E2EViewFrames.taggedView("report.thread.show.0.0", in: w) { top.scrollToVisible(top.bounds) }
      try await self.windowAtRest(ctx, "thread scrolled to top", in: w)

      // Show me on the switch: Settings at Pages & Links, the box on its row, the card the Dew team's.
      let settingsButton = try ctx.unwrap(E2EViewFrames.frame("report.thread.show.0.0", in: w), "Show me")
      await E2EInput.click(at: NSPoint(x: settingsButton.midX, y: settingsButton.midY), in: w)
      try await ctx.waitUntil("Settings at Pages & Links", timeout: 3) {
        if case .accountPreferences(.pagesAndLinks)? = env.modals.modal { return true } else { return false }
      }
      try await ctx.waitUntil("the box on the switch", timeout: 5) { GuidePlayer.shared.pointedAt?.id == "settings.preview-links" }
      ctx.expectEqual(GuidePlayer.shared.look.byline, "Dew team", "the card is the Dew team's")
      ctx.expectEqual(GuidePlayer.shared.cardNote, "Turn this on to see a link's address when you hover it.", "the team's note")
      try await self.windowAtRest(ctx, "guide card on switch settled", in: w)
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
      try await self.windowAtRest(ctx, "guide card done settled", in: w)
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
      try await self.windowAtRest(ctx, "guide card on sidebar settled", in: w)
      _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "report-show-sidebar")
      GuidePlayer.shared.end()
      try await ctx.waitUntil("the sidebar hidden again", timeout: 3) { !app.layout.guideHoldsSidebar && !app.layout.sidebarVisible }
    }

    s.test("reports: a thread whose Dew team reply arrives after it opens grows its card to hold it; a click in the answer field takes the keyboard and keeps the thread",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "answer@example.com", name: "Answer")
      // The reply read already: no "The Dew team has a question" toast over the window, and opening the thread changes
      // nothing in the list.
      let notice = backend.reports.onNotice
      backend.reports.onNotice = nil
      ctx.onCleanup {
        backend.reports.onNotice = notice
        env.modals.dismiss()
        _ = try? await E2EDew.mock(ctx, "POST", "/__mock/hold-report-thread", body: ["ms": 0])
      }

      let sent = try await backend.reports.send(DewReportSubmission(kind: .problem, text: "Pages go blank after my Mac wakes from sleep.",
                                                                    app: ReportDetails.current().app, mac: ReportDetails.current().mac))
      try await E2EDew.mock(ctx, "POST", "/__mock/report-status", body: ["code": sent.code, "status": "needs_info"])
      try await E2EDew.mock(ctx, "POST", "/__mock/report-reply", body: [
        "code": sent.code,
        "text": "Thanks for this. Which site was open when it went blank, and did it come back after a reload? A screenshot of the blank page helps too. "
          + "Does it happen with every page, or only with pages that were open for a while before the Mac went to sleep? "
          + "And does it still happen after you quit Dew and open it again?",
      ])
      await backend.reports.refresh()
      _ = try await backend.reports.thread(sent.code)
      ctx.expectEqual(backend.reports.unread, 0, "the reply read")
      // The server's round trip: the thread opens with the list's copy of the report and lays out, and its replies
      // arrive after. A long reply then needs a taller card: the one the thread opened in left the answer box, with its
      // paperclip and Send, under its edge, where a click reached the backdrop and closed the card.
      try await E2EDew.mock(ctx, "POST", "/__mock/hold-report-thread", body: ["ms": 800])

      // As the person goes: Your reports, then the report's row. The list's rows are made again once the server answers.
      let refreshed = backend.reports.lastRefresh
      env.modals.present(.reports(code: nil))
      try await ctx.waitUntil("the report in the list, refreshed", timeout: 5) {
        backend.reports.lastRefresh != refreshed && E2EViewFrames.frame("reports.row.\(sent.code)", in: w) != nil
      }
      try await self.windowAtRest(ctx, "reports list settled", in: w)
      let row = try ctx.unwrap(E2EViewFrames.frame("reports.row.\(sent.code)", in: w), "the row")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      @MainActor func labels(in view: NSView) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { labels(in: $0) }
      }
      @MainActor func answerField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityIdentifier() == "report.thread.reply" { return field }
        return view.subviews.lazy.compactMap { answerField(in: $0) }.first
      }
      try await ctx.waitUntil("the thread, before its replies", timeout: 5) { answerField(in: w.contentView!) != nil }
      ctx.expect(!labels(in: w.contentView!).contains { $0.hasPrefix("Thanks for this.") }, "the thread opened before its replies arrived")
      try await ctx.waitUntil("the Dew team's reply in the thread", timeout: 5) {
        labels(in: w.contentView!).contains { $0.hasPrefix("Thanks for this.") }
      }
      let field = try ctx.unwrap(answerField(in: w.contentView!), "the answer field")
      // Where a click in the field goes, read again as the card lays out (the field moves down as it grows).
      @MainActor func fieldPoint() -> NSPoint {
        let at = field.convert(field.bounds, to: nil)
        return NSPoint(x: at.minX + 20, y: at.midY)
      }
      @MainActor func hitsField() -> Bool {
        w.contentView?.hitTest(fieldPoint()).map { $0 === field || $0.isDescendant(of: field) } ?? false
      }
      // The card holds the field: the window's hit test reaches it there, not the backdrop behind the card. Polled, not
      // waited on: without it the expectations below say what's wrong and the click still shows what it does.
      _ = await ctx.poll(timeout: 3) { hitsField() }
      ctx.capture(w, "reports-thread-answer-field")
      let at = field.convert(field.bounds, to: nil)
      let point = fieldPoint()
      let hit = w.contentView?.hitTest(point)
      ctx.expect(hit.map { $0 === field || $0.isDescendant(of: field) } ?? false, "the answer field is where a click lands",
                 "hit \(hit.map { String(describing: type(of: $0)) } ?? "nil") at \(point), field \(at)")
      // ‹ Your reports above the title, the card's ✕ on its line, and Send at the answer box's end are on the card too.
      for (id, name) in [("report.thread.back", "‹ Your reports"), ("report.thread.close", "the card's ✕"), ("report.thread.send", "Send")] {
        let frame = try ctx.unwrap(E2EViewFrames.frame(id, in: w), name)
        let hit = w.contentView?.hitTest(NSPoint(x: frame.midX, y: frame.midY))
        ctx.expect(!(hit is ModalLayer.Backdrop), "\(name) is on the card, not the backdrop", "hit \(hit.map { String(describing: type(of: $0)) } ?? "nil")")
      }

      await E2EInput.click(at: point, in: w)
      _ = await ctx.poll(timeout: 2) { field.currentEditor() != nil }
      // Negative soak: verify the click does not dismiss the thread modal.
      _ = await ctx.poll(timeout: 0.3) {
        if case .reports? = env.modals.modal { return field.window !== w }
        return true
      }
      var open = false
      if case .reports? = env.modals.modal { open = field.window === w }
      ctx.expect(open, "the thread stays open after a click in the answer field", "modal: \(String(describing: env.modals.modal))")
      ctx.expect(field.currentEditor() != nil, "the answer field takes the keyboard")
      ctx.capture(w, "reports-thread-answer-field-clicked")
    }

    s.test("reports: a report's link opens it in Your reports: clicked in a page (which never loads and closes), from another app, and as dew://report/<code>; another app's other dew:// address opens nothing; signed out, the report opens once signed in",
           requires: [.fixtures, .shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "links@example.com", name: "Reporter")
      ctx.onCleanup {
        env.modals.dismiss()
        OwnLinkWaiting.waiting = nil
      }
      let sent = try await backend.reports.send(DewReportSubmission(kind: .problem, text: "Pages go blank after my Mac wakes from sleep.",
                                                                    app: ReportDetails.current().app, mac: ReportDetails.current().mac))
      try await E2EDew.mock(ctx, "POST", "/__mock/report-reply", body: ["code": sent.code, "text": "Which site was open when it went blank?"])
      let link = backend.config.apiBase.appendingPathComponent("reports").appendingPathComponent(sent.code)
      ctx.expectEqual(DewOwnLink.parse(link, apiBase: backend.config.apiBase), .report(code: sent.code), "the app reads its link")
      @MainActor func threadShows(_ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 10) {
          env.modals.modal == .reports(code: sent.code) && E2EViewFrames.frame("report.thread.reply", in: w) != nil
        }
        env.modals.dismiss()
        try await ctx.waitUntil("the card closed", timeout: 3) { env.modals.modal == nil }
      }
      let pages = { app.library.allTabs.filter { !$0.liveState.pendingDeletion }.count }

      // Clicked in a page: the report instead of the page, and the page that only held the link closes.
      let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: link, switchToTab: true), "a page with the link")
      try await ctx.waitUntil("the page that only held the link closed", timeout: 5) { tab.workspace == nil || tab.liveState.pendingDeletion }
      try await threadShows("the report's thread from a page")
      ctx.expect(try await E2EDew.requests(ctx, path: "/reports/\(sent.code)").isEmpty, "the link's page was never requested")

      // From another app (Dew the default browser), and the fallback page's Open in Dew: no page for either.
      let before = pages()
      delegate.open(link)
      try await threadShows("the report's thread from another app")
      delegate.open(try ctx.unwrap(URL(string: "dew://report/\(sent.code.lowercased())"), "dew://report"))
      try await threadShows("the report's thread from dew://report")
      ctx.expectEqual(pages(), before, "no page opened for them")

      // Any other dew:// address from another app: nothing opens (watched for a second).
      delegate.open(try ctx.unwrap(URL(string: "dew://extensions"), "dew://extensions"))
      let openedExtensions = await ctx.poll(timeout: 1.0, interval: 0.05) { pages() != before || env.modals.modal != nil }
      ctx.expect(!openedExtensions && pages() == before && env.modals.modal == nil, "nothing opened for dew://extensions")
      delegate.open(try ctx.unwrap(URL(string: "dew://report/not-a-code"), "a bad code"))
      let openedBad = await ctx.poll(timeout: 0.3, interval: 0.05) { pages() != before || env.modals.modal != nil }
      ctx.expect(!openedBad && pages() == before && env.modals.modal == nil, "nothing opened for a code that can't be one")

      // Signed out: the link waits, and the report opens once its account signs in.
      try E2EDew.signOut(ctx)
      delegate.open(link)
      try await ctx.waitUntil("the link waits for the sign-in", timeout: 5) { OwnLinkWaiting.waiting?.link == .report(code: sent.code) }
      ctx.expect(env.modals.modal != .reports(code: sent.code), "not opened while signed out")
      _ = try await E2EDew.signIn(ctx, email: "links@example.com", name: "Reporter")
      try await threadShows("the report's thread once signed in")
      ctx.expectEqual(pages(), before, "still no page")
    }

    s.test("reports: a report marked fixed in a later build says Fixed in that version and that it arrives with the next update; What's new for that build opens with Fixed for you",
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
      // The Dew team's fix link for it: the thread offers See the fix until this app has it.
      try await E2EDew.mock(ctx, "POST", "/__mock/fix", body: ["token": "R4F1XL1NK2", "title": "Pages go blank after sleep", "state": "nightly",
                                                               "build": 44, "version": "0.0.41", "reports": [sent.code]])
      await backend.reports.refresh()
      let fixed = try ctx.unwrap(backend.reports.reports.first, "the report")
      ctx.expectEqual(fixed.statusTitle(currentBuild: 43), "Fixed in 0.0.41", "the version it's fixed in")
      ctx.expectEqual(fixed.statusDetail(currentBuild: 43), "It arrives with your next update.", "not yet in this app")
      env.modals.present(.reports(code: sent.code))
      let link = try await ctx.visibleControl("report.thread.fix", in: w, "See the fix")
      // The link is as wide as its words, so none are cut.
      let words = ceil(("See the fix" as NSString).size(withAttributes: [.font: DewType.font(12)]).width)
      ctx.expect(link.width >= words, "See the fix fits its words: \(link.width) for \(words) pt")
      let scheme = app.preferences.colorScheme
      for dark in [false, true] {
        app.preferences.colorScheme = dark ? .dark : .light
        app.updatePalette()
        try await self.waitAppearance(ctx, in: w, dark: dark)
        ctx.capture(w, "reports-fixed-in-next-update-\(dark ? "dark" : "light")")
      }
      app.preferences.colorScheme = scheme
      app.updatePalette()
      env.modals.dismiss()

      // The update to 44 (a relaunch: the toast from build 43 isn't there any more): What's new opens with it.
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      app.modals.present(.whatsNew(WhatsNewCard(version: "0.0.41", build: 44,
                                                releases: [.init(build: 44, version: "0.0.41", notes: ["Split view keeps both pages' zoom"])],
                                                fromVersion: "0.0.40", fixesAfter: 43, fixesThrough: 44, afterUpdate: true)))
      try await ctx.waitUntil("Fixed for you", timeout: 5) { E2EViewFrames.frame("whatsNew.fixed", in: w) != nil }
      try await self.windowAtRest(ctx, "what's new settled", in: w)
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
        try await self.windowAtRest(ctx, "what's new card settled", in: w)
      }
      @MainActor func click(_ title: String) async throws {
        let button = try await ctx.visibleControl("promptModal.button.\(title)", in: w, title)
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        try await self.windowAtRest(ctx, "what's new after \(title)", in: w)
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
      await ctx.sleep(1.5)  // settle so any launch freezes are recorded before the baseline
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
      await ctx.sleep(1)  // gap separating the 400 ms freeze from the 150 ms hold
      usleep(150_000)
      try await ctx.waitUntil("the 400 ms hold is recorded", timeout: 15) {
        services.flightRecorder.freezes.dropFirst(kept).contains(where: held)
      }
      // Negative soak: verify the 150 ms hold does not produce a second freeze record.
      _ = await ctx.poll(timeout: 1.5) { services.flightRecorder.freezes.dropFirst(kept).filter(held).count > 1 }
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
      ctx.expect(bundle.attachments(crash: nil, includeCrash: false).contains { $0.name == "settings.json" },
                 "Dew's settings go on their own tick, ticked by default")
      bundle.includeSettings = false
      ctx.expect(!bundle.attachments(crash: nil, includeCrash: false).contains { $0.name == "settings.json" },
                 "unticking Dew's settings leaves them out")

      // The hourly limit: seven 400 ms holds after a fresh hour make six records; the seventh is counted. (400 ms, as
      // above: a hold just past 250 ms can end before a late watcher looks on a loaded Mac, and is then counted only
      // in the totals.)
      DewEngineBootstrap.resetMainFreezeBudgetForTesting()
      await ctx.sleep(0.5)  // settle after resetting the freeze budget
      let recorded = count("recorded")
      let notRecorded = count("notRecorded")
      @MainActor func counts() -> String {
        ["freezes", "recorded", "notRecorded", "nestedWaits"].map { "\($0) \(count($0))" }.joined(separator: ", ")
          + "; lengths \(stats()["freezeLengths"] ?? "?")"
      }
      ctx.log("before the seven holds: \(counts())")
      for _ in 0..<7 {
        usleep(400_000)
        await ctx.sleep(0.6)  // gap so the watcher records each 400 ms hold separately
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
      await ctx.sleep(2)  // warmup before measuring watcher overhead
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
      await measure("idle") { await ctx.sleep(10) }  // 10 s real-time idle measurement window
      // Scroll events through sendEvent: each one's delay is measured on the way in.
      await measure("scrolling") {
        for i in 0..<200 {
          if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(i % 40 < 20 ? -12 : 12), wheel2: 0, wheel3: 0),
             let event = NSEvent(cgEvent: e) {
            NSApp.postEvent(event, atStart: false)
          }
          await ctx.sleep(0.05)  // 20 Hz pacing across the 10 s scrolling measurement window
        }
      }
      ctx.expect(true, "measured")
    }

    s.test("reports: Dew is slow right now samples Dew, then the send sheet offers it with Dew's health (a chart), Dew's settings, recent problems and the log, ticked; Send carries what's ticked, redacted",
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
      await ctx.sleep(1)  // 1 s real-time interval between health samples so the second computes rates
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
      let rows = ["report.includeHealth", "report.includeSettings", "report.includeProblems", "report.includeLog"]
      do {
        try await ctx.waitUntil("health, settings, problems and the log", timeout: 30) { rows.allSatisfy { E2EViewFrames.frame($0, in: w) != nil } }
      } catch {
        ctx.capture(w, "reports-send-sheet-health-missing")
        throw error
      }
      try await self.windowAtRest(ctx, "slow report sheet settled", in: w)
      ctx.capture(w, "reports-send-sheet-health")

      // Recent problems unticked: it stays on the Mac.
      let problems = try ctx.unwrap(E2EViewFrames.frame("report.includeProblems", in: w), "Recent problems")
      await E2EInput.click(at: NSPoint(x: problems.minX + 7, y: problems.midY), in: w)
      try await self.windowAtRest(ctx, "after unticking recent problems", in: w)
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
      let health = files.first { $0["name"].string == "health.json" }?["text"].string ?? ""
      let samples = (try? JSONSerialization.jsonObject(with: Data(health.utf8)) as? [String: Any])?["samples"] as? [Any]
      ctx.expect((samples?.count ?? 0) >= 2, "the health file holds the samples (\(samples?.count ?? 0))", String(health.prefix(400)) + " … " + String(health.suffix(200)))
      // Dew's settings: every setting by its `dew settings` key, and nothing else.
      let settingsFile = files.first { $0["name"].string == "settings.json" }
      ctx.expect(settingsFile?["kind"].string == "health", "Dew's settings went, as a kind every server takes")
      let settings = (try? JSONSerialization.jsonObject(with: Data((settingsFile?["text"].string ?? "").utf8))) as? [String: Any]
      ctx.expect((settings?["settings"] as? [String: Any])?["unload-unused-pages"] is Bool && settings?.keys.count == 1,
                 "settings.json holds the settings", String((settingsFile?["text"].string ?? "").prefix(300)))
      ctx.expect(!(settingsFile?["text"].string ?? "").contains(NSHomeDirectory()), "and no folder")
      _ = ctx.attach(Data((settingsFile?["text"].string ?? "").utf8), name: "settings.json")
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
      try await self.windowAtRest(ctx, "send sheet settled while reading log", in: w)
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
      try await self.windowAtRest(ctx, "send waiting for log light settled", in: w)
      ctx.capture(w, "reports-send-waits-for-log-light")
      app.colorScheme = .dark
      try await self.waitAppearance(ctx, in: w, dark: true)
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
      try await self.windowAtRest(ctx, "second send sheet settled", in: w)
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
      try await self.windowAtRest(ctx, "third send sheet settled", in: w)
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
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing
      // otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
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
      try await self.windowAtRest(ctx, "window resized to 620 pt", in: w)

      // A standard wide modal's buttons, for the send sheet's to match (screenshots side by side).
      env.modals.present(.modalAlert(ModalContent(title: "Archive this workspace?", icon: .symbol("archivebox.fill"),
                                                  text: "Its pages close. Archived workspaces brings it back.",
                                                  buttons: [ModalButton(title: "Archive", style: .mainAction) {},
                                                            ModalButton(title: "Cancel", style: .cancelAction) {}]), large: true))
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        ctx.capture(w, "modal-standard-buttons-\(scheme.rawValue)")
      }
      app.colorScheme = .light
      env.modals.dismiss()
      try await ctx.waitUntil("standard modal dismissed", timeout: 3) { env.modals.modal == nil }
      try await self.windowAtRest(ctx, "standard modal dismissed settled", in: w)

      await services.recordHealth()
      await ctx.sleep(1)  // 1 s real-time interval between health samples so the second computes rates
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
      try await self.windowAtRest(ctx, "slow report sheet in short window settled", in: w)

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
      @MainActor func scroll(_ dy: CGFloat, times: Int) async throws {
        let sentScroll = w.contentView.flatMap { root in
          UISuites.firstDescendant(of: NSScrollView.self, in: root) {
            let f = $0.convert($0.bounds, to: nil)
            return abs(f.minX - list.minX) < 8 && abs(f.height - list.height) < 8
          }
        }
        for _ in 0..<times {
          let beforeY = sentScroll?.contentView.bounds.origin.y
          E2EInput.scroll(dy: dy, at: NSPoint(x: list.midX, y: list.midY), in: w)
          _ = await ctx.poll(timeout: 0.15, interval: 0.02) {
            guard let sentScroll, let beforeY else { return false }
            return abs(sentScroll.contentView.bounds.origin.y - beforeY) > 0.5
          }
        }
        try await self.windowAtRest(ctx, "sent list scroll settled", in: w)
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
      try await scroll(-40, times: 1)
      ctx.expect(fades() == (true, true), "partway, both edges fade", "\(fades())")
      ctx.capture(w, "reports-send-sheet-short-middle-light")

      // Scrolled to the end: the last row whole, inside the list, and the text field and Send where they were.
      try await scroll(-120, times: 6)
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
      try await self.waitAppearance(ctx, in: w, dark: true)
      ctx.capture(w, "reports-send-sheet-short-bottom-dark")
      try await scroll(40, times: 1)
      ctx.capture(w, "reports-send-sheet-short-middle-dark")
      try await scroll(120, times: 6)
      ctx.expect(fades() == (false, true), "back at the top, only the bottom fades", "\(fades())")
      ctx.capture(w, "reports-send-sheet-short-top-dark")
      app.colorScheme = .light
      env.modals.dismiss()
      try await ctx.waitUntil("short report sheet dismissed", timeout: 3) { env.modals.modal == nil }
      try await self.windowAtRest(ctx, "short report sheet dismissed settled", in: w)

      // Scroll bars always shown (a mouse, or System Settings): the rows end before the system's scroller, so See
      // everything and each row's right end are whole ("See everyth" when they were laid out under it).
      ReportSheet.SentScroll.forcedLegacy = true
      ctx.onCleanup { ReportSheet.SentScroll.forcedLegacy = nil }
      backend.reports.drafts[.problem] = "Everything stutters when I switch workspaces."
      env.modals.present(.report(ReportRequest(kind: .problem)))
      @MainActor func views(_ view: NSView?) -> [NSView] { guard let view else { return [] }; return [view] + view.subviews.flatMap(views) }
      @MainActor func everything() -> [NSView] { views(w.contentView) + (w.childWindows ?? []).flatMap { views($0.contentView) } }
      try await ctx.waitUntil("the sheet with See everything", timeout: 10) { everything().contains { $0 is ReportSheet.SentHeader } }
      try await self.windowAtRest(ctx, "legacy scroller sheet settled", in: w)
      let all = everything()
      let sentScroll = try ctx.unwrap(all.lazy.compactMap { $0 as? ReportSheet.SentScroll }.first, "Sent with it")
      let scrollView = try ctx.unwrap(sentScroll.subviews.lazy.compactMap { $0 as? NSScrollView }.first, "its scroll view")
      ctx.expect(scrollView.scrollerStyle == .legacy && scrollView.verticalScroller.map { !$0.isHidden } == true, "an always-shown scroller")
      let visible = scrollView.contentView.convert(scrollView.contentView.bounds, to: nil)
      let header = try ctx.unwrap(all.lazy.compactMap { $0 as? ReportSheet.SentHeader }.first, "Sent with it's heading")
      let link = header.seeAll.convert(header.seeAll.bounds, to: nil)
      // The link's words end 10 pt inside its frame (`SentHeader.layout`).
      ctx.expect(link.maxX - 10 <= visible.maxX + 0.5, "See everything ends before the scroller (\(Int(link.maxX - 10)) ≤ \(Int(visible.maxX)))")
      let rowEnds = all.filter { $0 is ReportSheet.SentRow || $0 is ReportSheet.Check || $0 is ReportSheet.SentHeader }.map { $0.convert($0.bounds, to: nil).maxX }
      ctx.expect(!rowEnds.isEmpty && rowEnds.allSatisfy { $0 <= visible.maxX + 0.5 }, "every row ends before it", "\(rowEnds.map { Int($0) }) ≤ \(Int(visible.maxX))")
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        ctx.capture(w, "reports-send-sheet-legacy-scroller-\(scheme.rawValue)")
      }
      app.colorScheme = .light
      env.modals.dismiss()
      ReportSheet.SentScroll.forcedLegacy = nil
      try await ctx.waitUntil("legacy scroller sheet dismissed", timeout: 3) { env.modals.modal == nil }
      try await self.windowAtRest(ctx, "legacy scroller sheet dismissed settled", in: w)

      // An idea: two rows, no scrolling, the sheet its own height.
      env.run(.suggestIdea)
      try await ctx.waitUntil("the idea sheet", timeout: 5) { E2EViewFrames.frame("report.sentScroll", in: w) != nil }
      try await self.windowAtRest(ctx, "idea sheet settled", in: w)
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

    s.test("reports: the person's screenshots go with a report and an answer: chips with a thumbnail, name and size, ✕ takes one off, a pasted picture is Pasted picture; Send uploads the cleaned copies and shows how far; the thread lists them and Delete files takes them",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing
      // otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "pictures@example.com", name: "Pictures")
      let scheme = app.preferences.colorScheme
      let uploader = backend.reports.fileUploader
      let root = URL(fileURLWithPath: "/tmp/report-media-e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      ctx.onCleanup {
        app.colorScheme = scheme
        backend.reports.fileUploader = uploader
        backend.reports.drafts = [:]
        env.modals.dismiss()
        try? FileManager.default.removeItem(at: root)
      }
      app.colorScheme = .light

      /// A screenshot-like PNG (a window on a desktop) with a location, as a phone's would have.
      @MainActor func picture(_ name: String, width: Int, height: Int, hue: CGFloat) throws -> URL {
        let url = root.appendingPathComponent(name)
        let context = try ctx.unwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "a context")
        context.setFillColor(NSColor(hue: hue, saturation: 0.35, brightness: 0.9, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: width / 8, y: height / 8, width: width * 3 / 4, height: height * 3 / 4))
        context.setFillColor(NSColor(hue: hue, saturation: 0.7, brightness: 0.7, alpha: 1).cgColor)
        context.fill(CGRect(x: width / 8, y: height * 3 / 4, width: width * 3 / 4, height: height / 8))
        let destination = try ctx.unwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil), "a PNG")
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 37.33, kCGImagePropertyGPSLatitudeRef: "N",
                                    kCGImagePropertyGPSLongitude: 122.03, kCGImagePropertyGPSLongitudeRef: "W"]
        CGImageDestinationAddImage(destination, try ctx.unwrap(context.makeImage(), "the image"), [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        _ = CGImageDestinationFinalize(destination)
        return url
      }
      @MainActor func windowViews() -> [NSView] {
        func all(_ view: NSView?) -> [NSView] { guard let view else { return [] }; return [view] + view.subviews.flatMap(all) }
        func windows(_ window: NSWindow) -> [NSWindow] { [window] + (window.childWindows ?? []).flatMap(windows) }
        return windows(w).flatMap { all($0.contentView) }
      }
      @MainActor func strips() -> [ReportMediaStrip] {
        func all(_ view: NSView?) -> [NSView] { guard let view else { return [] }; return [view] + view.subviews.flatMap(all) }
        func windows(_ window: NSWindow) -> [NSWindow] { [window] + (window.childWindows ?? []).flatMap(windows) }
        return windows(w).flatMap { all($0.contentView) }.compactMap { $0 as? ReportMediaStrip }
      }
      /// Light, then dark (`<name>-dark`), for design rule P1.
      @MainActor func shownViews() -> [NSView] {
        func all(_ view: NSView?) -> [NSView] { guard let view else { return [] }; return [view] + view.subviews.flatMap(all) }
        func windows(_ window: NSWindow) -> [NSWindow] { [window] + (window.childWindows ?? []).flatMap(windows) }
        return windows(w).flatMap { all($0.contentView) }
      }
      @MainActor func identified(_ id: String) -> [NSView] { shownViews().filter { $0.accessibilityIdentifier() == id } }
      /// Light, then dark (`<name>-dark`), for design rule P1: cropped to `around`'s views and 24 pt round them (the
      /// part that changed), else the window.
      @MainActor func captureBoth(_ name: String, around: @escaping @MainActor () -> [NSView] = { [] }) async throws {
        for (scheme, suffix) in [(ColorSchemeSetting.light, ""), (ColorSchemeSetting.dark, "-dark")] {
          app.colorScheme = scheme
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          let views = around().filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
          guard let window = views.first?.window else { ctx.capture(w, name + suffix); continue }
          PixelScreen.grabbed(window, name + suffix)
          guard let image = E2ECapture.windowImage(window) else { ctx.capture(w, name + suffix); continue }
          let union = views.map { $0.convert($0.bounds, to: nil) }.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -24, dy: -24)
          let scale = CGFloat(image.width) / window.frame.width
          let pixels = CGRect(x: union.minX * scale, y: (window.frame.height - union.maxY) * scale, width: union.width * scale,
                              height: union.height * scale).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
          if let cropped = image.cropping(to: pixels), let png = E2ECapture.pngData(cropped) {
            _ = ctx.attach(png, name: E2EContext.slug(name + suffix) + ".png")
          }
        }
        app.colorScheme = .light
        try await self.waitAppearance(ctx, in: w, dark: false)
      }
      /// The same with Reduce Transparency and Increase Contrast on (design rule P3), for this run alone.
      @MainActor func captureAccessible(_ name: String, around: @escaping @MainActor () -> [NSView]) async throws {
        MaxGlass.showDisplayOptionsForTests(increaseContrast: true, reduceTransparency: true)
        try await self.windowAtRest(ctx, "accessible display options settled", in: w)
        try await captureBoth(name, around: around)
        MaxGlass.showMacDisplayOptionsForTests()
        try await self.windowAtRest(ctx, "restored display options settled", in: w)
      }
      @MainActor func labels(_ view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(labels)
      }
      @MainActor func windowsLabels() -> [String] {
        func windows(_ window: NSWindow) -> [NSWindow] { [window] + (window.childWindows ?? []).flatMap(windows) }
        return windows(w).flatMap { labels($0.contentView) }
      }
      @MainActor func click(_ id: String) throws {
        let frame = try ctx.unwrap(E2EViewFrames.frame(id, in: w), id)
        Task { await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w) }
      }

      backend.reports.drafts[.problem] = "The sidebar goes blank after I drag a page between workspaces. Screenshot attached."
      env.modals.present(.report(ReportRequest(kind: .problem)))
      try await ctx.waitUntil("the send sheet's Add link", timeout: 5) { E2EViewFrames.frame("report.media.add", in: w) != nil }
      try await self.windowAtRest(ctx, "media send sheet settled", in: w)
      ctx.capture(w, "reports-media-send-sheet-before")
      let draft = try ctx.unwrap(strips().first?.draft, "the sheet's pictures")

      // Two chosen files and a pasted picture.
      let blank = try picture("Sidebar blank.png", width: 1440, height: 900, hue: 0.58)
      let other = try picture("Workspaces.png", width: 1200, height: 800, hue: 0.08)
      draft.add([.file(blank), .file(other)])
      try await ctx.waitUntil("the two files ready", timeout: 10) { draft.items.count == 2 && draft.preparing == 0 }
      // A picture alone on the clipboard (a screenshot's copy): nothing a plain-text view reads itself.
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setData(try Data(contentsOf: try picture("clip.png", width: 640, height: 400, hue: 0.33)), forType: .png)
      ctx.expect(ReportMediaDraft.accepts(pasteboard), "a picture on the clipboard is taken")
      // Pasted into the report's text as ⌘V does: Paste is on for picture data alone (a plain-text view turns it on only
      // for words, links and file names), and takes it. While a report is on its way its pictures are locked, and Paste
      // is off.
      @MainActor func reportText() -> ReportSheet.PictureTakingTextView? {
        func all(_ view: NSView?) -> [NSView] { guard let view else { return [] }; return [view] + view.subviews.flatMap(all) }
        func windows(_ window: NSWindow) -> [NSWindow] { [window] + (window.childWindows ?? []).flatMap(windows) }
        return windows(w).flatMap { all($0.contentView) }.lazy.compactMap { $0 as? ReportSheet.PictureTakingTextView }.first
      }
      let text = try ctx.unwrap(reportText(), "the report's text")
      draft.locked = true
      ctx.expect(!E2EInput.menuPaste(into: text), "Paste is off while the pictures are locked")
      draft.locked = false
      ctx.expect(E2EInput.menuPaste(into: text), "Paste is on for a picture alone")
      try await ctx.waitUntil("three chips", timeout: 10) { draft.items.count == 3 && draft.preparing == 0 }
      ctx.expectEqual(draft.items.map(\.name), ["Sidebar blank.png", "Workspaces.png", "Pasted picture.png"], "names as they go")
      ctx.expect(draft.items.allSatisfy { $0.thumbnail != nil && $0.file.path.hasPrefix(DewReportMediaPrep.root.path) },
                 "each has a thumbnail, and a cleaned copy in Dew's own folder")
      for item in draft.items {
        let props = CGImageSourceCreateWithURL(item.file as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
        ctx.expect(props?[kCGImagePropertyGPSDictionary] == nil, "\(item.name) goes without its location")
      }
      try await ctx.waitUntil("their chips", timeout: 3) { E2EViewFrames.frame("report.media.chip.2", in: w) != nil }
      try await self.windowAtRest(ctx, "media chips settled", in: w)
      try await captureBoth("reports-media-send-sheet-after", around: { strips() })
      try await captureAccessible("reports-media-strip-rt-ic", around: { strips() })

      // A drag over the sheet shows where it goes.
      var sheetView: NSView? = strips().first
      while let view = sheetView, !(view is ReportSheet) { sheetView = view.superview }
      let sheet = try ctx.unwrap(sheetView as? ReportSheet, "the send sheet")
      sheet.dropOutlineShown = true
      try await self.windowAtRest(ctx, "drop outline settled", in: w)
      try await captureBoth("reports-media-drop")
      sheet.dropOutlineShown = false

      // A file that isn't a picture or movie is refused in red, by name.
      let notes = root.appendingPathComponent("notes.txt")
      try "steps".write(to: notes, atomically: true, encoding: .utf8)
      draft.add([.file(notes)])
      try await ctx.waitUntil("the refusal", timeout: 10) { draft.problem != nil && draft.preparing == 0 }
      ctx.expectEqual(draft.problem, "notes.txt isn't a picture or a video. Add a screenshot or a screen recording instead.", "why it's refused, and what to add")
      ctx.expectEqual(draft.items.count, 3, "nothing added")
      try await self.windowAtRest(ctx, "refusal banner settled", in: w)
      try await captureBoth("reports-media-refused", around: { strips() })

      // One that can't be read: why, and what to do instead (design rule K27).
      let broken = root.appendingPathComponent("Broken.png")
      try Data("not a picture".utf8).write(to: broken)
      draft.add([.file(broken)])
      try await ctx.waitUntil("why it couldn't be read", timeout: 10) { draft.problem?.hasPrefix("Dew couldn't read") == true && draft.preparing == 0 }
      ctx.expectEqual(draft.problem, "Dew couldn't read Broken.png. Open it in Preview or QuickTime, save a copy, and add that.", "what to do")
      try await self.windowAtRest(ctx, "unreadable refusal banner settled", in: w)
      try await captureBoth("reports-media-refused-unreadable", around: { strips() })

      // One still being made ready (a dropped picture its app hasn't written yet): a chip of its own with a spinner and
      // its name (design rule K26), where the picture's chip will be.
      let (promised, written) = AsyncStream<URL?>.makeStream()
      let dropFolder = root.appendingPathComponent("drop-\(UUID().uuidString.prefix(6))", isDirectory: true)
      try FileManager.default.createDirectory(at: dropFolder, withIntermediateDirectories: true)
      draft.add([.promised(DewAgentPicturePasteboard.PromisedDrop(folder: dropFolder, stream: promised))])
      try await ctx.waitUntil("its waiting chip", timeout: 5) { E2EViewFrames.frame("report.media.waiting.0", in: w) != nil }
      ctx.expectEqual(draft.pending.map(\.name), ["Dropped picture"], "named as what it is")
      try await self.windowAtRest(ctx, "preparing chip settled", in: w)
      try await captureBoth("reports-media-preparing", around: { strips() })
      written.yield(try picture("Dropped.png", width: 900, height: 600, hue: 0.9))
      written.finish()
      try await ctx.waitUntil("its chip in its place", timeout: 10) { draft.preparing == 0 && draft.items.count == 4 }
      ctx.expect(E2EViewFrames.frame("report.media.waiting.0", in: w) == nil, "the waiting chip gone")
      draft.remove(draft.items[3].id)
      // A turn apart (ids given in one turn from one place all stay, `ViewAnchors.tag`), then three chips again.
      try await self.windowAtRest(ctx, "three chips settled", in: w)
      try await ctx.waitUntil("three chips again", timeout: 3) { E2EViewFrames.frame("report.media.chip.3", in: w) == nil }
      ctx.expect(E2EViewFrames.frame("report.media.chip.3", in: w) == nil, "three chips again")

      // ✕ on the second takes it off.
      let second = draft.items[1].id
      draft.remove(second)
      try await ctx.waitUntil("two chips", timeout: 3) { E2EViewFrames.frame("report.media.chip.2", in: w) == nil }
      ctx.expectEqual(draft.items.map(\.name), ["Sidebar blank.png", "Pasted picture.png"], "the second is off")

      // Send: the uploads go first, held halfway through the first to see how far Send has got.
      let slow = HeldUploader(base: uploader)
      ctx.onCleanup { slow.release() }
      backend.reports.fileUploader = slow
      try click("report.send")
      // Send reads Dew's log first (up to ReportBundle.logWait), then uploads.
      try await ctx.waitUntil("an upload halfway", timeout: 25) { slow.waiting }
      try await self.windowAtRest(ctx, "upload progress settled", in: w)
      try await captureBoth("reports-media-sending", around: { strips() + identified("report.send") })
      // While it goes, the chips stay as they are: ✕, Add, a drop or a paste change nothing, and the copies stay.
      ctx.expect(draft.locked, "the chips are locked while it sends")
      draft.remove(draft.items[0].id)
      draft.add([.file(blank)])
      ctx.expectEqual(draft.items.count, 2, "✕ and Add change nothing while it sends")
      ctx.expectEqual(draft.preparing, 0, "nothing is being added")
      ctx.expect(draft.items.allSatisfy { FileManager.default.fileExists(atPath: $0.file.path) }, "their copies are still there")
      slow.release()
      try await ctx.waitUntil("the report reached the server", timeout: 25) {
        (try? await E2EDew.mock(ctx, "GET", "/__mock/reports"))?.array?.count == 1
      }
      let sent = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.first, "the sent report")
      let code = try ctx.unwrap(sent["code"].string, "its code")
      // The person's own, after Dew's files (ticked by default on a problem).
      let files = (sent["attachments"].array ?? []).filter { ["picture", "recording"].contains($0["kind"].string ?? "") }
      ctx.expectEqual(files.map { $0["name"].string ?? "" }, ["Sidebar blank.png", "Pasted picture.png"], "both went, in order")
      ctx.expectEqual(files.map { $0["kind"].string ?? "" }, ["picture", "picture"], "as pictures")
      ctx.expectEqual(files.map { $0["contentType"].string ?? "" }, ["image/png", "image/png"], "as PNG")
      ctx.expect(files.allSatisfy { ($0["bytes"].int ?? 0) > 0 && ($0["sha256"].string?.count ?? 0) == 64 }, "with their bytes and hash")
      try await ctx.waitUntil("the sheet closes", timeout: 5) { env.modals.modal == nil }

      // The thread lists them; an answer can be a picture alone.
      env.modals.present(.reports(code: code))
      try await ctx.waitUntil("the thread's answer field", timeout: 5) { E2EViewFrames.frame("report.thread.reply", in: w) != nil }
      try await self.windowAtRest(ctx, "media thread settled", in: w)
      try await captureBoth("reports-media-thread", around: { identified("report.thread") })

      // An answer across several lines: the box grows with it, and the paperclip and Send stay on its last line.
      let replyField = try ctx.unwrap(windowViews().lazy.compactMap { $0 as? NSTextField }.first { $0.accessibilityIdentifier() == "report.thread.reply" },
                                      "the answer field")
      replyField.window?.makeFirstResponder(replyField)
      let editor = try ctx.unwrap(replyField.currentEditor() as? NSTextView, "the field's editor")
      let metrics = ReportThread.Answer.lines(replyField.font)
      editor.insertText("It went blank again this morning after I dragged a page from Work to Home. The sidebar came back once I switched "
                        + "workspaces twice, but the page I dragged was gone from both of them.", replacementRange: NSRange(location: NSNotFound, length: 0))
      try await ctx.waitUntil("answer field grew to multiple lines", timeout: 3) {
        (E2EViewFrames.frame("report.thread.reply", in: w)?.height ?? 0) >= metrics.first + metrics.next - 0.5
      }
      try await self.windowAtRest(ctx, "multiline answer settled", in: w)
      let lines = try ctx.unwrap(E2EViewFrames.frame("report.thread.reply", in: w), "the answer field")
      // At the field's own font (it follows Text size): one line as the field draws it, and each line after.
      ctx.expect(lines.height >= metrics.first + metrics.next - 0.5, "the field grows to its lines (\(Int(lines.height)) pt)")
      for id in ["report.thread.send", "report.thread.media.add"] {
        let icon = try ctx.unwrap(E2EViewFrames.frame(id, in: w), id)
        // Window coordinates grow upward: the last line is the field's bottom one.
        ctx.expect(abs(icon.midY - (lines.minY + metrics.first / 2)) < 1.5, "\(id) on the field's last line", "\(icon) by \(lines)")
        ctx.expect(icon.minX > lines.maxX, "\(id) after the field, in its box")
      }
      // A card with a back link: the ✕ is on the link's row, level with it, and the title (three lines here) has the
      // whole width.
      @MainActor func onScreen(_ view: NSView) -> CGRect { view.window?.convertToScreen(view.convert(view.bounds, to: nil)) ?? .zero }
      let titleText = try ctx.unwrap(backend.reports.reports.first { $0.code == code }?.title, "the report's title")
      let titleLabel = try ctx.unwrap(windowViews().lazy.compactMap { $0 as? NSTextField }.first { $0.stringValue == titleText && ($0.font?.pointSize ?? 0) >= 20 },
                                      "the title")
      let closeButton = try ctx.unwrap(windowViews().first { $0 is DewCloseButton && $0.accessibilityIdentifier() == "report.thread.close" }, "the ✕")
      let titleFrame = onScreen(titleLabel), closeFrame = onScreen(closeButton)
      let titleLine = NSLayoutManager().defaultLineHeight(for: try ctx.unwrap(titleLabel.font, "the title's font"))
      ctx.expect(titleFrame.height > titleLine * 1.5, "the title wraps (\(Int(titleFrame.height)) pt, \(Int(titleLine)) a line)")
      let backLink = try ctx.unwrap(windowViews().first { $0 is LinkButton && $0.accessibilityIdentifier() == "report.thread.back" }, "Your reports")
      let backFrame = onScreen(backLink)
      ctx.expect(abs(closeFrame.midY - backFrame.midY) < 1.5, "the ✕ level with Your reports", "✕ \(closeFrame) by \(backFrame)")
      ctx.expect(titleFrame.maxX > closeFrame.minX, "the title runs under the ✕'s column", "\(titleFrame) by \(closeFrame)")
      try await captureBoth("reports-thread-multiline", around: { identified("report.thread") })
      // Past six lines the box stops growing and the field scrolls: the caret, at the end, is still in view.
      editor.insertText(String(repeating: " Then it happened again on the next drag.", count: 12), replacementRange: NSRange(location: NSNotFound, length: 0))
      try await self.windowAtRest(ctx, "capped answer field settled", in: w)
      let capped = try ctx.unwrap(E2EViewFrames.frame("report.thread.reply", in: w), "the answer field")
      ctx.expect(capped.height <= ceil(metrics.first + metrics.next * 5) + 0.5, "six lines at most (\(Int(capped.height)) pt)")
      let end = (editor.string as NSString).length
      editor.setSelectedRange(NSRange(location: end, length: 0))
      editor.scrollRangeToVisible(NSRange(location: end, length: 0))
      if let layout = editor.layoutManager, let container = editor.textContainer {
        let glyph = layout.glyphIndexForCharacter(at: max(0, end - 1))
        let last = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
          .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
        ctx.expect(editor.visibleRect.intersects(last), "the last line is in view", "\(last) in \(editor.visibleRect)")
        ctx.expect(editor.frame.height > editor.visibleRect.height + 17, "and the first ones scrolled out of it")
      }
      try await self.windowAtRest(ctx, "scrolled answer field settled", in: w)
      ctx.capture(w, "reports-thread-answer-scrolls")
      editor.selectAll(nil)
      editor.delete(nil)
      try await self.windowAtRest(ctx, "cleared answer field settled", in: w)

      let threadDraft = try ctx.unwrap(strips().first?.draft, "the thread's pictures")
      threadDraft.add([.file(try picture("Still blank.png", width: 1280, height: 800, hue: 0.75))])
      try await ctx.waitUntil("its chip", timeout: 10) { E2EViewFrames.frame("report.thread.media.chip.0", in: w) != nil }
      try await self.windowAtRest(ctx, "reply media chip settled", in: w)
      ctx.capture(w, "reports-media-reply-field")
      try await captureAccessible("reports-media-message-box-rt-ic", around: { strips() + identified("report.thread.reply") })
      backend.reports.fileUploader = uploader
      try click("report.thread.send")
      try await ctx.waitUntil("the answer reached the server", timeout: 15) {
        ((try? await E2EDew.mock(ctx, "GET", "/__mock/reports"))?.array?.first?["messages"].array?.count ?? 0) == 1
      }
      let answered = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.first, "the report")
      let message = answered["messages"].array?.first
      ctx.expectEqual(message?["text"].string, "", "a picture alone")
      ctx.expectEqual(message?["files"].array?.map { $0["name"].string ?? "" }, ["Still blank.png"], "the answer's picture")
      ctx.expectEqual(answered["attachments"].array?.last?["reply"].bool, true, "kept with the report, as an answer's")
      try await ctx.waitUntil("the chip goes once it's sent", timeout: 5) { threadDraft.items.isEmpty }
      try await self.windowAtRest(ctx, "answered thread settled", in: w)
      try await captureBoth("reports-media-thread-answered", around: { identified("report.thread") })

      // Delete all files, on its own line under them, asks first (the shared dialog, destructive); Delete takes all three
      // and the thread comes back without them.
      try await ctx.waitUntil("Delete all files", timeout: 5) { E2EViewFrames.frame("report.thread.deleteAttachments", in: w) != nil }
      try await self.windowAtRest(ctx, "delete row settled", in: w)
      try await captureBoth("reports-delete-row", around: { shownViews().filter { $0 is ReportThread.DeleteRow || $0 is ReportThread.AttachmentRow } })
      // An answer being written waits while the question is up: Cancel brings the thread back with its words and picture.
      @MainActor func answerField() -> NSTextField? {
        shownViews().lazy.compactMap { $0 as? NSTextField }.first { $0.accessibilityIdentifier() == "report.thread.reply" }
      }
      try ctx.unwrap(answerField(), "the answer field").stringValue = "Half an answer"
      let writing = try ctx.unwrap(strips().first?.draft, "the answer's pictures")
      writing.add([.file(try picture("Waiting.png", width: 640, height: 400, hue: 0.2))])
      try await ctx.waitUntil("its chip", timeout: 10) { writing.items.count == 1 && writing.preparing == 0 }
      try click("report.thread.deleteAttachments")
      try await ctx.waitUntil("the question", timeout: 5) { E2EViewFrames.frame("modal.button.Cancel", in: w) != nil }
      try click("modal.button.Cancel")
      try await ctx.waitUntil("the thread again", timeout: 5) { answerField() != nil && strips().first?.draft.items.count == 1 }
      ctx.expectEqual(answerField()?.stringValue, "Half an answer", "the words kept")
      let parked = try ctx.unwrap(strips().first?.draft.items.first, "the picture kept")
      ctx.expect(parked.name == "Waiting.png" && FileManager.default.fileExists(atPath: parked.file.path), "the picture kept, its copy too")
      // The thread made again has its messages, over Delete all files, once the server answers: then it's where the click goes.
      try await ctx.waitUntil("the answer in the thread", timeout: 5) { windowsLabels().contains { $0.contains("Still blank.png") } }
      try await self.taggedAtRest(ctx, "report.thread.deleteAttachments", "Delete all files button settled", in: w)
      try click("report.thread.deleteAttachments")
      try await ctx.waitUntil("the question", timeout: 5) {
        if case .modalAlert(let content, _)? = env.modals.modal { return content.title == "Delete all files?" && content.destructive }
        return false
      }
      try await ctx.waitUntil("its Delete", timeout: 5) { E2EViewFrames.frame("modal.button.Delete", in: w) != nil }
      try await self.windowAtRest(ctx, "delete confirm modal settled", in: w)
      try await captureBoth("reports-delete-confirm", around: { identified("modal.dialog") })
      try click("modal.button.Delete")
      try await ctx.waitUntil("the files are gone", timeout: 10) {
        ((try? await E2EDew.mock(ctx, "GET", "/__mock/reports"))?.array?.first?["attachments"].array?.count ?? -1) == 0
      }
      try await ctx.waitUntil("the thread again", timeout: 5) {
        if case .reports(let shown)? = env.modals.modal { return shown == code }
        return false
      }
      ctx.expect(backend.reports.reports.first?.attachments.isEmpty == true, "the app's copy has none")
      // The answer that was a picture alone says its files went.
      try await ctx.waitUntil("Files deleted in the thread", timeout: 5) { windowsLabels().contains("Files deleted") }
      try await self.windowAtRest(ctx, "files deleted thread settled", in: w)
      try await captureBoth("reports-media-files-deleted", around: { identified("report.thread") })

      // The card's ways out: Your reports above the title goes back to the list, and the ✕ on its row closes it (no
      // Done, no button row).
      let back = try ctx.unwrap(E2EViewFrames.frame("report.thread.back", in: w), "Your reports")
      let threadClose = try ctx.unwrap(E2EViewFrames.frame("report.thread.close", in: w), "the thread's ✕")
      let reply = try ctx.unwrap(E2EViewFrames.frame("report.thread.reply", in: w), "the answer field")
      ctx.expect(abs(back.midY - threadClose.midY) < 1.5 && back.minX < threadClose.minX, "Your reports at the top left, the ✕ on its row")
      ctx.expect(threadClose.minY > reply.maxY, "the ✕ at the top, over the thread")
      try click("report.thread.back")
      try await ctx.waitUntil("the list", timeout: 5) { E2EViewFrames.frame("reports.row.\(code)", in: w) != nil }
      try await ctx.waitUntil("the list's ✕", timeout: 5) { E2EViewFrames.frame("reports.close", in: w) != nil }
      try await self.windowAtRest(ctx, "reports list settled", in: w)
      // Its two buttons (design rule K3): side by side, one width, trailing; Report a problem the filled one, last.
      let idea = try ctx.unwrap(E2EViewFrames.frame("reports.suggestIdea", in: w), "Suggest an idea")
      let problem = try ctx.unwrap(E2EViewFrames.frame("reports.reportProblem", in: w), "Report a problem")
      ctx.expect(abs(idea.width - problem.width) < 0.5 && idea.width >= 128, "one width, at least 128 pt", "\(idea.width) and \(problem.width)")
      ctx.expect(abs(idea.minY - problem.minY) < 0.5 && idea.maxX < problem.minX, "side by side, Suggest an idea first")
      try await captureBoth("reports-list-close", around: { identified("reports.list") })
      try click("reports.close")
      try await ctx.waitUntil("the list closes", timeout: 5) { env.modals.modal == nil }
      env.modals.present(.reports(code: code))
      // Its ✕ is made again as its messages come.
      try await ctx.waitUntil("the thread's messages and its ✕", timeout: 5) {
        windowsLabels().contains("Files deleted") && E2EViewFrames.frame("report.thread.close", in: w) != nil
      }
      try await self.windowAtRest(ctx, "reopened thread settled", in: w)
      try click("report.thread.close")
      try await ctx.waitUntil("the thread closes", timeout: 5) { env.modals.modal == nil }

      // A report that doesn't go after its sheet was taken away (another modal over it): "Report not sent" with Try again,
      // which opens the sheet again with its words and its picture; their copy is kept meanwhile.
      env.modals.dismiss()
      let failing = HeldUploader(base: uploader, fails: true)
      ctx.onCleanup { failing.release() }
      backend.reports.fileUploader = failing
      backend.reports.drafts[.problem] = "It went blank again after a drag."
      env.modals.present(.report(ReportRequest(kind: .problem)))
      try await ctx.waitUntil("the sheet", timeout: 5) { E2EViewFrames.frame("report.media.add", in: w) != nil }
      let again = try ctx.unwrap(strips().first?.draft, "the sheet's pictures")
      again.add([.file(try picture("Again.png", width: 800, height: 500, hue: 0.4))])
      try await ctx.waitUntil("its chip", timeout: 10) { again.items.count == 1 && again.preparing == 0 }
      try click("report.send")
      try await ctx.waitUntil("its upload halfway", timeout: 25) { failing.waiting }
      env.modals.present(.help)
      failing.release()
      let toasts = app.activeApp.toasts
      try await ctx.waitUntil("Report not sent", timeout: 10) { toasts.toasts.contains { $0.id == "report.retry.problem" } }
      let kept = backend.reports.keptMedia["problem"] ?? []
      ctx.expect(kept.count == 1 && kept.allSatisfy { FileManager.default.fileExists(atPath: $0.file.path) }, "its picture's copy is kept")
      ctx.expectEqual(toasts.toasts.first { $0.id == "report.retry.problem" }?.action?.title, "Try again", "the toast's action")
      ctx.expectEqual(toasts.toasts.first { $0.id == "report.retry.problem" }?.text, "Dew couldn't connect. Check your internet connection.",
                      "what went wrong, in words (K27)")
      env.modals.dismiss()
      try await ctx.waitUntil("help modal dismissed", timeout: 3) { env.modals.modal == nil }
      try await self.windowAtRest(ctx, "report-not-sent toast settled", in: w)
      try await captureBoth("reports-not-sent-toast")
      backend.reports.fileUploader = uploader
      toasts.performAction(id: "report.retry.problem")
      try await ctx.waitUntil("the sheet again, with its picture", timeout: 10) { strips().first?.draft.items.count == 1 }
      ctx.expectEqual(strips().first?.draft.items.first?.name, "Again.png", "its picture")
      ctx.expectEqual(backend.reports.drafts[.problem], "It went blank again after a drag.", "its words")
      ctx.expect(backend.reports.keptMedia.isEmpty, "the sheet has the copies now")
      // Closed without sending: the copies go with it.
      let copies = strips().first?.draft.items.map(\.file) ?? []
      env.modals.dismiss()
      try await ctx.waitUntil("the copies gone", timeout: 5) { copies.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } }
    }
  }
}

/// Uploads that wait halfway until the test lets them go on (E2E: Send's "Sending… N%").
private final class HeldUploader: DewReportFileUploading, @unchecked Sendable {
  let base: any DewReportFileUploading
  /// Let go, the upload fails (the network went) rather than going on.
  let fails: Bool
  private let lock = NSLock()
  private var held = true
  private var _waiting = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  var waiting: Bool { lock.withLock { _waiting } }

  init(base: any DewReportFileUploading, fails: Bool = false) { self.base = base; self.fails = fails }

  func release() {
    let resume: [CheckedContinuation<Void, Never>] = lock.withLock {
      held = false
      let pending = waiters
      waiters = []
      return pending
    }
    for waiter in resume { waiter.resume() }
  }

  func upload(_ file: URL, contentType: String, to url: URL, sent: @escaping @Sendable (Int64) -> Void) async throws -> String {
    let bytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    sent(bytes / 2)
    await withCheckedContinuation { continuation in
      let wait = lock.withLock { () -> Bool in
        _waiting = true
        guard held else { return false }
        waiters.append(continuation)
        return true
      }
      if !wait { continuation.resume() }
    }
    if fails { throw URLError(.networkConnectionLost) }
    return try await base.upload(file, contentType: contentType, to: url, sent: sent)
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
    // simulated slow OSLog read to test ReportBundle.logWait timeout and waiting UI.
    try? await Task.sleep(for: .seconds(delay))
    return await base.logText(since: since, limit: limit)
  }
  func helperCrashDumps(since: Date) -> [URL] { base.helperCrashDumps(since: since) }
  func metricKitPayloads(since: Date) -> [URL] { base.metricKitPayloads(since: since) }
  func captureSlow() async -> [DewReportAttachment] { await base.captureSlow() }
}
