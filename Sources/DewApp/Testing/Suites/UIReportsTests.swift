import AppKit
import DewCore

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
      var notices: [Int] = []
      backend.reports.onNotice = { report in notices.append(report.number); notice?(report) }
      ctx.onCleanup {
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
      try await ctx.waitUntil("the report reached the server", timeout: 5) {
        (try? await E2EDew.mock(ctx, "GET", "/__mock/reports"))?.array?.count == 1
      }
      let sent = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.first, "the sent report")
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
      try await E2EDew.mock(ctx, "POST", "/__mock/report-status", body: ["number": 1, "status": "needs_info"])
      try await E2EDew.mock(ctx, "POST", "/__mock/report-reply", body: ["number": 1, "text": "Which site was open when it went blank?"])
      await backend.reports.refresh()
      ctx.expectEqual(notices, [1], "one notice")
      ctx.expectEqual(backend.reports.unread, 1, "unread")
      await backend.reports.refresh()
      ctx.expectEqual(notices, [1], "not twice")

      env.modals.present(.help)
      await ctx.sleep(0.6)
      ctx.capture(w, "reports-help")
      env.modals.present(.reports(number: nil))
      try await ctx.waitUntil("the report in the list", timeout: 5) { E2EViewFrames.frame("reports.row.1", in: w) != nil }
      await ctx.sleep(0.4)
      ctx.capture(w, "reports-list")
      let row = try ctx.unwrap(E2EViewFrames.frame("reports.row.1", in: w), "the row")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("read: no longer unread", timeout: 5) { backend.reports.unread == 0 }
      await ctx.sleep(0.4)
      ctx.capture(w, "reports-thread")
      let state = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.first, "the report")
      ctx.expectEqual(state["unread"].bool, false, "the server knows it was seen")
    }

    s.test("reports: a report marked fixed in a later build says Fixed in that version and that it arrives with the next update; What's new for that build opens with Fixed what you reported",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "fixed@example.com", name: "Fixed")
      let build = WhatsNewModalView.currentBuild
      ctx.onCleanup {
        WhatsNewModalView.currentBuild = build
        env.modals.dismiss()
        app.modals.dismiss()
      }

      // Sent from build 43; the Dew team marks it fixed in 44 (0.0.41), with what the fix is.
      let sent = try await backend.reports.send(DewReportSubmission(kind: .problem, text: "Pages go blank after my Mac wakes from sleep.",
                                                                    app: .init(version: "0.0.40 (43)", build: 43), mac: ReportDetails.current().mac))
      try await E2EDew.mock(ctx, "POST", "/__mock/report-status", body: [
        "number": sent.number, "status": "fixed", "fixedInBuild": 44, "fixedInVersion": "0.0.41",
        "fixedNote": "Pages stay put after waking from sleep",
      ])
      await backend.reports.refresh()
      let fixed = try ctx.unwrap(backend.reports.reports.first, "the report")
      ctx.expectEqual(fixed.statusTitle(currentBuild: 43), "Fixed in 0.0.41", "the version it's fixed in")
      ctx.expectEqual(fixed.statusDetail(currentBuild: 43), "It arrives with your next update.", "not yet in this app")
      WhatsNewModalView.currentBuild = { 43 }
      env.modals.present(.reports(number: sent.number))
      await ctx.sleep(0.8)
      ctx.capture(w, "reports-fixed-in-next-update")
      env.modals.dismiss()

      // The update to 44 (a relaunch: the toast from build 43 isn't there any more): What's new opens with it.
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      WhatsNewModalView.currentBuild = { 44 }
      app.modals.present(.whatsNew([WhatsNewHistory.Release(build: 44, version: "0.0.41", notes: ["Split view keeps both pages' zoom"])], since: 43))
      try await ctx.waitUntil("Fixed what you reported", timeout: 5) { E2EViewFrames.frame("whatsNew.fixed", in: w) != nil }
      await ctx.sleep(0.4)
      ctx.capture(w, "whats-new-fixed-what-you-reported")
      ctx.expect(E2EViewFrames.frame("whatsNew.added", in: w) == nil, "no ideas among them")
    }
  }
}
