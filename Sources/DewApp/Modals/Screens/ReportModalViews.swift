import AppKit
import DewCore
import SwiftUI

// Help's reports: the send sheet for a problem or an idea, which shows everything that
// goes with it before it's sent, and Your reports, the list and each report's thread with the Dew team. No AI: it works
// with Settings › AI off.

/// `.report`: "Report a problem" / "Suggest an idea".
struct ReportSheetView: View {
  let request: ReportRequest
  /// The window it shows in: the sheet is at most its height less `ReportSheetRoom.margin` above and below, and moves up
  /// to stay inside it; past that, "Sent with it" scrolls (2026-11-10). Only this sheet: other modals are as before.
  var room: ReportSheetRoom?
  @State private var sheetHeight: CGFloat = 0
  @FocusState private var focusedRow: String?
  @Environment(\.commandEnvironment) private var env
  @Environment(Palette.self) private var palette
  @State private var text = ""
  @State private var crash: ReportCrashAttachment?
  @State private var includeCrash = false
  @State private var bundle = ReportBundle()
  @State private var sending = false
  /// Send was pressed while Dew's log was still being read: it goes once the log is in (`ReportBundle.waitForLog`).
  @State private var waitingForLog = false
  @State private var error: String?
  @FocusState private var editorFocused: Bool
  private let details = ReportDetails.current()

  private var isProblem: Bool { request.kind == .problem }
  private var backend: DewBackend? { env?.backend }
  private var signedIn: Bool { backend?.account.isSignedIn == true }
  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  /// Counted as the server counts (UTF-16).
  private var length: Int { DewReportLimits.length(trimmed) }
  /// What's ticked, by size (built once; dumps by file size): nothing is re-encoded or read as the person types.
  private var selection: (bytes: Int, count: Int) { isProblem ? bundle.selection(crash: crash, includeCrash: includeCrash) : (0, 0) }
  private var tooMuch: Bool { selection.bytes > DewReportLimits.attachments || selection.count > DewReportLimits.attachmentCount }
  private var canSend: Bool {
    signedIn && !sending && !trimmed.isEmpty && length <= DewReportLimits.text && !bundle.capturingSlow && !tooMuch
  }

  var body: some View {
    ModalDialogView(title: isProblem ? "Report a problem" : "Suggest an idea",
                    icon: .symbol(isProblem ? "exclamationmark.bubble.fill" : "lightbulb.fill"),
                    text: isProblem ? "Say what happened and what you expected. The Dew team reads every report."
                                    : "Say what you'd like Dew to do, and why. The Dew team reads every idea.",
                    style: .wide, contentHasButtons: true) {
      VStack(alignment: .leading, spacing: 16) {
        editor
        ReportSentScroll(focused: focusedRow) { sentList }
        if tooMuch {
          Text("That's more than a report can carry (\(ReportBundle.size(DewReportLimits.attachments))). Untick something.")
            .font(.callout).foregroundColor(.alert)
            .accessibilityIdentifier("report.tooMuch")
        }
        if let error {
          Text(error).font(.callout).foregroundColor(.alert).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("report.error")
        }
        buttons
      }
    }
    .modifier(ReportSheetFit(room: room, height: $sheetHeight))
    .onAppear(perform: load)
    .onDisappear(perform: ReportSheetView.removePreview)
    .onChange(of: text) { _, value in backend?.reports.drafts[request.kind] = value }
  }

  private var editor: some View {
    ZStack(alignment: .topLeading) {
      TextEditor(text: $text)
        .font(.body)
        .scrollContentBackground(.hidden)
        .focused($editorFocused)
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .accessibilityIdentifier("report.text")
        .e2eFrame("report.text")
      if text.isEmpty {
        Text(isProblem ? "Pages go blank after my Mac wakes from sleep…" : "A way to…")
          .foregroundStyle(.tertiary)
          .padding(.horizontal, 11)
          .padding(.vertical, 8)
          .allowsHitTesting(false)
      }
    }
    // 130 pt, down to 80 in a short window before "Sent with it" goes under about four rows (`ReportSentScroll`).
    .frame(minHeight: 80, idealHeight: 130, maxHeight: 130)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    .overlay(alignment: .bottomTrailing) {
      if length > DewReportLimits.text - 500 {
        Text("\(length) / \(DewReportLimits.text)")
          .font(.caption).foregroundStyle(length > DewReportLimits.text ? Color.alert : Color.secondary)
          .padding(8)
      }
    }
  }

  /// Everything that goes, one row each.
  private var sentList: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Sent with it").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        if isProblem {
          // Every ticked file, as it would go, in a folder of its own.
          Button("See everything") { ReportSheetView.showEverything(bundle.attachments(crash: crash, includeCrash: includeCrash)) }
            .buttonStyle(.link).dewButtonPointer()
            .disabled(selection.count == 0)
            .accessibilityIdentifier("report.seeEverything")
        }
      }
      ReportSentRow(icon: "app.badge", title: "Dew \(details.app.version)")
      ReportSentRow(icon: "laptopcomputer", title: details.macLine)
      if isProblem { diagnosticRows }
      if isProblem, let crash {
        HStack(spacing: 8) {
          Toggle(isOn: $includeCrash) {
            Text(crashTitle(crash)).lineLimit(1)
          }
          .toggleStyle(.checkbox)
          .disabled(crash.tooLarge)
          .focused($focusedRow, equals: "report.includeCrash")
          .id("report.includeCrash")
          .accessibilityIdentifier("report.includeCrash")
          .e2eFrame("report.includeCrash")
          // What's sent, not the original: a copy with the redactions, shown in Finder.
          Button("Show") { ReportSheetView.showRedacted(crash) }
            .buttonStyle(.link).dewButtonPointer()
            .accessibilityIdentifier("report.showCrash")
        }
        Text(crash.tooLarge ? "It's too large to send." : "Your name and folders are taken out before it's sent.")
          .font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
      }
    }
    .font(.callout)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("report.sent")
    .e2eFrame("report.sent")
  }

  /// The flight recorder's rows: health, recent problems, the log, "Dew is slow right now", crash dumps, macOS's reports.
  @ViewBuilder private var diagnosticRows: some View {
    if request.slow || !bundle.slow.isEmpty {
      if bundle.capturingSlow {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small).frame(width: 14)
          Text("Watching Dew for 10 seconds…")
        }
        .accessibilityIdentifier("report.slowCapturing")
        .e2eFrame("report.slowCapturing")
      } else if bundle.slowFailed {
        HStack(spacing: 8) {
          Image(systemName: "exclamationmark.triangle").frame(width: 14).foregroundStyle(.secondary)
          Text("macOS didn't let Dew sample itself. Dew's health below still has the last seconds.").foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("report.slowFailed")
      } else if !bundle.slow.isEmpty {
        check($bundle.includeSlow, "Dew was slow: what Dew and its GPU process were doing for 3 seconds",
              size: bundle.slow.reduce(0) { $0 + $1.bytes }, id: "report.includeSlow")
      }
    }
    if let label = bundle.healthLabel {
      check($bundle.includeHealth, label, id: "report.includeHealth")
      if !bundle.samples.isEmpty { ReportHealthChart(samples: bundle.samples).padding(.leading, 22) }
    }
    if !bundle.events.isEmpty {
      let problems = bundle.problems
      check($bundle.includeProblems, problems.isEmpty ? "What Dew noted, last 2 hours, with each page's site: no problems"
                                                      : "Recent problems, with each page's site: \(problems.prefix(3).joined(separator: ", "))",
            id: "report.includeProblems")
    }
    if let log = bundle.log {
      if !log.isEmpty {
        check($bundle.includeLog, "Dew's log (addresses and your name taken out)", size: log.utf8.count, id: "report.includeLog")
      }
    } else {
      // Still being read: its tick is there already, so it can be left out without waiting (Send's wait ends too).
      HStack(spacing: 8) {
        check($bundle.includeLog, "Dew's log (addresses and your name taken out)", id: "report.includeLogReading")
        if bundle.includeLog {
          ProgressView().controlSize(.small)
          Text("Reading…").foregroundStyle(.secondary)
        }
      }
    }
    if !bundle.dumps.isEmpty {
      check($bundle.includeDumps, "Crash dumps from the last day (\(bundle.dumps.count))", size: bundle.dumpBytes,
            id: "report.includeDumps")
      Text("Dew's and its helpers'. They can hold parts of the pages that were open, private ones too, and their addresses, and folder and user names in file paths.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 22)
    }
    if !bundle.payloads.isEmpty {
      check($bundle.includePayloads, "macOS's reports on Dew from the last week (\(bundle.payloads.count))", size: bundle.payloadBytes,
            id: "report.includePayloads")
    }
  }

  private func check(_ isOn: Binding<Bool>, _ title: String, size: Int? = nil, id: String) -> some View {
    Toggle(isOn: isOn) {
      Text(size.map { "\(title) · \(ReportBundle.size($0))" } ?? title).lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }
    .toggleStyle(.checkbox)
    .focused($focusedRow, equals: id)
    .id(id)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }

  private func crashTitle(_ crash: ReportCrashAttachment) -> String {
    let when = crash.time.formatted(date: .abbreviated, time: .shortened)
    let size = ByteCountFormatter.string(fromByteCount: Int64(crash.bytes), countStyle: .file)
    return "Dew's crash report from \(when) (\(size))"
  }

  /// Send (⌘↩, it's a text field: ↩ is a new line) and Cancel (esc), as every modal's buttons are drawn
  /// (`ModalActionButtonView`): in the modals' row against the right edge, 2 pt out, Send rightmost (`ModalButtonRow`);
  /// together on the left, their keycaps after the title, when it doesn't fit.
  @ViewBuilder private var buttons: some View {
    if !signedIn {
      Text("What you wrote stays here until you sign in.").font(.callout).foregroundStyle(.secondary)
    }
    ViewThatFits(in: .horizontal) {
      ModalButtonRow(roles: [.mainAction, .cancelAction], outset: 2) { sheetButtons(inRow: true) }
      HStack(spacing: 8) {
        sheetButtons(inRow: false)
        Spacer()
      }
      .padding(.leading, -2)
    }
  }

  @ViewBuilder private func sheetButtons(inRow: Bool) -> some View {
    if signedIn {
      ModalActionButtonView(button: ModalButton(title: waitingForLog ? "Reading Dew's log…" : sending ? "Sending…" : "Send", keyboardShortcuts: ["command", "return"],
                                                style: .mainAction) { send() }, skinny: false, inRow: inRow)
        .disabled(!canSend)
        .accessibilityIdentifier("report.send")
        .e2eFrame("report.send")
        .e2eFrame(waitingForLog ? "report.sendWaitsForLog" : "report.sendReady")
    } else {
      ModalActionButtonView(button: ModalButton(title: "Sign in to send", style: .mainAction, shortcutEnabled: false) {
        env?.modals.present(.signIn)
      }, skinny: false, inRow: inRow)
      .accessibilityIdentifier("report.signIn")
    }
    ModalActionButtonView(button: ModalButton(title: "Cancel", style: .cancelAction) { env?.modals.dismiss() }, skinny: false, inRow: inRow)
      .accessibilityIdentifier("report.cancel")
      .e2eFrame("report.cancel")
  }

  private func load() {
    text = backend?.reports.drafts[request.kind] ?? ""
    editorFocused = true
    guard isProblem else { return }
    let source = env?.diagnostics
    let slow = request.slow
    Task { await bundle.load(source, slow: slow) }
    let path = request.crashReportPath
    let fromNote = request.fromCrashNote
    let appName = Bundle.main.executableURL?.lastPathComponent ?? "Dew"
    let bundleID = Bundle.main.bundleIdentifier ?? LaunchOptions.productionBundleIdentifier
    let directories = ReportSheetView.crashDirectories
    Task {
      let found = await Task.detached(priority: .userInitiated) {
        ReportCrashAttachment.find(path: path, in: directories, appName: appName, appBundleID: bundleID)
      }.value
      crash = found
      bundle.setCrash(found)
      // Ticked only for the note's own report: a page crash has none, and Dew's latest crash may be another one.
      let own = path.flatMap { CrashReports.reportFile(at: $0)?.resolvingSymlinksInPath() }
      includeCrash = fromNote && own != nil && found?.url.resolvingSymlinksInPath() == own && found?.tooLarge == false
    }
  }

  /// Where Show writes the redacted copy; removed when the sheet closes.
  static var previewFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Dew report preview", isDirectory: true) }

  static func removePreview() { try? FileManager.default.removeItem(at: previewFolder) }

  /// Writes the redacted report, exactly as it would be sent, to a temporary folder of its own and shows it in Finder.
  static func showRedacted(_ crash: ReportCrashAttachment) {
    let folder = previewFolder
    try? FileManager.default.removeItem(at: folder)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(crash.name)
    guard (try? crash.redacted.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
    CrashNoteFinder.show(file, true)
  }

  /// Writes every file the report would carry, as it would be sent, to the preview folder and shows it in Finder.
  static func showEverything(_ attachments: [DewReportAttachment]) {
    let folder = previewFolder
    try? FileManager.default.removeItem(at: folder)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for attachment in attachments {
      let file = folder.appendingPathComponent(attachment.name)
      if let text = attachment.text { try? text.write(to: file, atomically: true, encoding: .utf8) }
      if let base64 = attachment.base64, let data = Data(base64Encoded: base64) { try? data.write(to: file) }
    }
    CrashNoteFinder.show(folder, false)
  }

  /// Where Dew's crash reports are looked for (E2E points it at a made-up folder).
  static var crashDirectories: [URL] = CrashReports.directories

  /// Send always carries the log when it's ticked: still being read, the button says "Reading Dew's log…" and the
  /// report goes once it's in, or after `ReportBundle.logWait` with a line saying it wasn't ready.
  private func send() {
    guard canSend, let backend else { return }
    sending = true
    error = nil
    let env = self.env
    let fromNote = request.fromCrashNote
    let modalID = env?.modals.modalID
    let bundle = self.bundle
    Task {
      if isProblem, bundle.includeLog, bundle.log == nil {
        waitingForLog = true
        await bundle.waitForLog()
        waitingForLog = false
        // Closed (or another modal opened) while waiting: nothing goes.
        guard env?.modals.modalID == modalID else { sending = false; return }
      }
      let submission = DewReportSubmission(
        kind: request.kind, text: trimmed, app: details.app, mac: details.mac,
        attachments: isProblem ? bundle.attachments(crash: crash, includeCrash: includeCrash) : [])
      do {
        let report = try await backend.reports.send(submission)
        if fromNote { (env?.context as? AppState)?.crashNoteReported() }
        // Sent: the sheet closes, unless the person has gone on to another modal meanwhile.
        if env?.modals.modalID == modalID { env?.modals.dismiss() }
        backend.toast?("\(report.kind == .idea ? "Idea" : "Report") sent: \(report.code)", "Follow it in Help › Your reports.", "checkmark.circle.fill", false)
      } catch {
        sending = false
        self.error = DewAPIError.from(error).errorDescription
      }
    }
  }
}

private struct ReportSentRow: View {
  let icon: String
  let title: String
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: icon).frame(width: 14).foregroundStyle(.secondary)
      Text(title).lineLimit(1).truncationMode(.middle)
    }
  }
}

// MARK: - Your reports

/// `.reports`: what the person has sent, newest change first; a report opens its thread in place.
struct ReportsModalView: View {
  let code: String?
  @Environment(\.commandEnvironment) private var env
  @State private var open: String?
  @State private var loading = true

  private var store: ReportsStore? { env?.backend?.reports }

  var body: some View {
    Group {
      if let open {
        ReportThreadView(code: open) { self.open = nil }
      } else {
        list
      }
    }
    .onAppear {
      open = code
      Task {
        await store?.refresh()
        loading = false
      }
    }
  }

  private var list: some View {
    ModalDialogView(title: "Your reports", icon: .symbol("tray.full.fill"),
                    text: "What you've sent, and what the Dew team says. Open one to read it or answer.",
                    style: .wide, contentHasButtons: true) {
      VStack(alignment: .leading, spacing: 14) {
        if env?.backend?.account.isSignedIn != true {
          Text("Sign in to see your reports.").foregroundStyle(.secondary)
        } else if let reports = store?.reports, !reports.isEmpty {
          CappedScroll(maxHeight: 330) {
            VStack(spacing: 2) {
              ForEach(reports) { report in
                ReportRow(report: report) { open = report.code }
              }
            }
          }
        } else {
          Text(loading ? "Looking…" : "Nothing sent yet. Report a problem or suggest an idea, and it shows here.")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("reports.empty")
        }
        // The modals' row against the right edge (`ModalButtonRow`), Done with the cancels; as before when it doesn't fit.
        ViewThatFits(in: .horizontal) {
          ModalButtonRow(roles: [.secondaryAction, .secondaryAction, .cancelAction]) { listButtons(inRow: true) }
          HStack(spacing: 8) { listButtons(inRow: false) }
        }
      }
    }
    .accessibilityIdentifier("reports.list")
  }

  /// `inRow`: in the modals' row (`ModalButtonRow`), each as wide as the row gives it, its title 15 pt in; else side by
  /// side from the left, Done at the far end.
  @ViewBuilder private func listButtons(inRow: Bool) -> some View {
    Button { env?.modals.present(.report(ReportRequest(kind: .problem))) } label: { rowTitle("Report a problem", inRow: inRow) }
      .buttonStyle(ModalKeyButtonStyle(.secondaryAction))
    Button { env?.modals.present(.report(ReportRequest(kind: .idea))) } label: { rowTitle("Suggest an idea", inRow: inRow) }
      .buttonStyle(ModalKeyButtonStyle(.secondaryAction))
    if !inRow { Spacer() }
    Button { env?.modals.dismiss() } label: { rowTitle("Done", inRow: inRow) }
      .buttonStyle(ModalKeyButtonStyle(.cancelAction))
      .keyboardShortcut(.cancelAction)
  }

  private func rowTitle(_ title: String, inRow: Bool) -> some View {
    Text(title).frame(maxWidth: inRow ? .infinity : nil, alignment: .leading)
  }
}

private struct ReportRow: View {
  let report: DewReport
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(alignment: .top, spacing: 10) {
        Circle().fill(report.unread ? Color.accentColor : .clear).frame(width: 7, height: 7).padding(.top, 6)
        VStack(alignment: .leading, spacing: 2) {
          Text(report.title).lineLimit(1).font(.body.weight(report.unread ? .semibold : .regular))
          Text("\(report.code) · \(report.statusTitle(currentBuild: AppVersion.build())) · \(report.updated.formatted(.relative(presentation: .named)))")
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 4)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 7)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .accessibilityIdentifier("reports.row.\(report.code)")
    .e2eFrame("reports.row.\(report.code)")
  }
}

/// One report: its status in the person's words, what they wrote, the thread, and a field to answer.
private struct ReportThreadView: View {
  let code: String
  let back: () -> Void
  @Environment(\.commandEnvironment) private var env
  @State private var thread: DewAPIClient.ReportThread?
  @State private var reply = ""
  @State private var sending = false
  @State private var error: String?

  private var store: ReportsStore? { env?.backend?.reports }
  private var report: DewReport? { thread?.ticket ?? store?.reports.first { $0.code == code } }
  private var trimmed: String { reply.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    ModalDialogView(title: report?.title ?? code,
                    icon: .symbol(report?.kind == .idea ? "lightbulb.fill" : "exclamationmark.bubble.fill"),
                    style: .wide, contentHasButtons: true) {
      VStack(alignment: .leading, spacing: 14) {
        if let report {
          status(report)
          CappedScroll(maxHeight: 260) {
            VStack(alignment: .leading, spacing: 10) {
              ReportBubble(author: "You", text: report.text, date: report.created, mine: true)
              ForEach(thread?.messages ?? []) { message in
                ReportBubble(author: message.author == .dew ? "Dew team" : "You", text: message.text, date: message.date,
                             mine: message.author == .person)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          attachments(report)
          answer
        } else {
          Text("Looking…").foregroundStyle(.secondary)
        }
        if let error { Text(error).font(.callout).foregroundColor(.alert).accessibilityIdentifier("report.thread.error") }
        HStack {
          Button("‹ Your reports") { back() }
            .buttonStyle(ModalKeyButtonStyle(.secondaryAction))
            .accessibilityIdentifier("report.thread.back")
          Spacer()
          Button("Done") { env?.modals.dismiss() }
            .buttonStyle(ModalKeyButtonStyle(.cancelAction))
            .keyboardShortcut(.cancelAction)
        }
      }
    }
    .accessibilityIdentifier("report.thread")
    .task { await load() }
  }

  private func status(_ report: DewReport) -> some View {
    let build = AppVersion.build()
    return VStack(alignment: .leading, spacing: 2) {
      Text("\(report.code) · \(report.statusTitle(currentBuild: build))").font(.body.weight(.semibold))
        .accessibilityIdentifier("report.thread.status")
      Text(report.statusDetail(currentBuild: build)).font(.callout).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func attachments(_ report: DewReport) -> some View {
    if let crash = report.attachments.first(where: { $0.kind == "crash" }) {
      HStack(spacing: 8) {
        Image(systemName: "paperclip").foregroundStyle(.secondary)
        Text("Crash report sent (\(ByteCountFormatter.string(fromByteCount: Int64(crash.bytes), countStyle: .file)))")
        Button("Delete it") { deleteAttachments() }.buttonStyle(.link).dewButtonPointer()
          .accessibilityIdentifier("report.thread.deleteAttachments")
      }
      .font(.callout)
    }
  }

  private var answer: some View {
    HStack(alignment: .bottom, spacing: 8) {
      TextField(report?.status == .needsInfo ? "Answer the Dew team" : "Add to it", text: $reply, axis: .vertical)
        .lineLimit(1...4)
        .textFieldStyle(.plain)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
        .onSubmit { send() }
        .accessibilityIdentifier("report.thread.reply")
      Button(sending ? "Sending…" : "Send") { send() }
        .buttonStyle(ModalKeyButtonStyle(.mainAction))
        .disabled(sending || trimmed.isEmpty || DewReportLimits.length(trimmed) > DewReportLimits.reply)
        .accessibilityIdentifier("report.thread.send")
    }
  }

  private func load() async {
    guard let store else { return }
    do { thread = try await store.thread(code) } catch { self.error = DewAPIError.from(error).errorDescription }
  }

  private func send() {
    // ⏎ in the field comes here too: the same limit as the Send button.
    guard let store, !sending, !trimmed.isEmpty, DewReportLimits.length(trimmed) <= DewReportLimits.reply else { return }
    sending = true
    error = nil
    let text = trimmed
    Task {
      do {
        thread = try await store.reply(code, text: text)
        reply = ""
      } catch {
        self.error = DewAPIError.from(error).errorDescription
      }
      sending = false
    }
  }

  private func deleteAttachments() {
    guard let store else { return }
    Task {
      do {
        let updated = try await store.deleteAttachments(code)
        thread?.ticket = updated
      } catch {
        self.error = DewAPIError.from(error).errorDescription
      }
    }
  }
}

private struct ReportBubble: View {
  let author: String
  let text: String
  let date: Date
  let mine: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("\(author) · \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
      Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(mine ? Color.primary.opacity(0.05) : Color.accentColor.opacity(0.10)))
  }
}

/// A scroll view only as tall as what's in it, up to `maxHeight` (a plain one takes all the height it's offered).
/// Where the send sheet may be in its window (`CommandModalLayer` passes it): the window's height, the top bar's, and how
/// far below the top bar the layer puts the sheet (`ModalLayout.topOffset`).
struct ReportSheetRoom: Equatable {
  var windowHeight: CGFloat
  var topBar: CGFloat
  var top: CGFloat
  static let margin: CGFloat = 24

  /// The window's height less the top bar and `margin` above and below (never so small the sheet can't show its top).
  var maxHeight: CGFloat { max(300, windowHeight - topBar - 2 * Self.margin) }

  /// How far a sheet this tall moves up from where the layer puts it, to keep `margin` below it: none while it fits, and
  /// at `maxHeight` up to `margin` under the top bar, centred. Moved only as far as needed, so it never jumps as rows come.
  func lift(for height: CGFloat) -> CGFloat {
    let overflow = topBar + top + min(height, maxHeight) - (windowHeight - Self.margin)
    return max(0, min(top - Self.margin, overflow))
  }
}

/// The send sheet sized against `ReportSheetRoom.maxHeight` instead of what's left below where the layer puts it, then
/// moved up (`lift`) to fit. Without a room (previews), as it is.
private struct ReportSheetFit: ViewModifier {
  let room: ReportSheetRoom?
  @Binding var height: CGFloat

  func body(content: Content) -> some View {
    if let room {
      ProposedHeight(height: room.maxHeight) { content }
        .e2eFrame("report.sheet")
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .offset(y: -room.lift(for: height))
    } else {
      content.e2eFrame("report.sheet")
    }
  }
}

/// Offers its child `height` (its natural size up to that), whatever its parent offers.
private struct ProposedHeight: Layout {
  let height: CGFloat
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let child = subviews.first else { return .zero }
    let size = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: height))
    return CGSize(width: size.width, height: min(size.height, height))
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

/// "Sent with it": as tall as its rows while the sheet fits its window; past that, the room that's left (it gives way
/// first), scrolling, with a soft edge where more is above or below. A checkbox reached with Tab scrolls into view.
private struct ReportSentScroll<Content: View>: View {
  let focused: String?
  @ViewBuilder let content: () -> Content
  /// The rows' frame in the scroll view's own space: its top above 0 when scrolled down, its bottom past `viewport` while
  /// more is below. (`onScrollGeometryChange` gave no first value, so the edges stayed unfaded until a scroll.)
  @State private var rows: CGRect = .zero
  @State private var viewport: CGFloat = 0
  /// System Settings › Appearance › Show scroll bars: Always (or a mouse): the system's scroller stays, and can be dragged.
  @State private var legacyScrollers = NSScroller.preferredScrollerStyle == .legacy
  /// Tall enough to dim most of a row.
  static var fade: CGFloat { 36 }
  /// The least it shows once it scrolls: the heading and about four rows (the text field above gives way first).
  static var least: CGFloat { 120 }
  private static var space: String { "report.sentScroll" }

  private var moreAbove: Bool { rows.minY < -1 }
  private var moreBelow: Bool { viewport > 0 && rows.maxY > viewport + 1 }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        content()
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { rows = $0 }
      }
      .coordinateSpace(.named(Self.space))
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
      // Overlay scrollers show only while scrolling: the list draws its own (`indicator`), in view while there's more.
      // Always-shown ones stay, so they can be dragged.
      .scrollIndicators(legacyScrollers ? .automatic : .hidden)
      .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
        legacyScrollers = NSScroller.preferredScrollerStyle == .legacy
      }
      .mask {
        VStack(spacing: 0) {
          edge(.top).frame(height: moreAbove ? Self.fade : 0)
          Color.black
          edge(.bottom).frame(height: moreBelow ? Self.fade : 0)
        }
      }
      // Where it fades, for the E2E tests (nothing drawn).
      .overlay(alignment: .top) {
        if moreAbove { Color.clear.frame(height: Self.fade).allowsHitTesting(false).e2eFrame("report.sentScroll.fadeAbove") }
      }
      .overlay(alignment: .bottom) {
        if moreBelow { Color.clear.frame(height: Self.fade).allowsHitTesting(false).e2eFrame("report.sentScroll.fadeBelow") }
      }
      .overlay(alignment: .topTrailing) { indicator }
      .onChange(of: focused) { _, id in
        if let id { withAnimation(Motion.scaled(.easeOut(duration: 0.2))) { proxy.scrollTo(id) } }
      }
    }
    .frame(minHeight: min(rows.height, Self.least), maxHeight: max(rows.height, 1))
    .layoutPriority(-1)
    .e2eFrame("report.sentScroll")
  }

  /// A scroll bar's thumb in the sheet's margin, right of the rows: how much of the list shows and where, while it scrolls.
  @ViewBuilder private var indicator: some View {
    if !legacyScrollers, moreAbove || moreBelow, rows.height > viewport, viewport > 0 {
      let thumb = max(24, viewport * viewport / rows.height)
      let progress = min(1, max(0, -rows.minY / (rows.height - viewport)))
      Capsule()
        .fill(Color.primary.opacity(0.3))
        .frame(width: 4, height: thumb)
        .e2eFrame("report.sentScroll.indicator")  // before the offset, so it moves with the thumb
        .offset(x: 16, y: progress * (viewport - thumb))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }

  /// Opaque inside, nearly clear at the edge where rows go out of sight.
  private func edge(_ side: VerticalEdge) -> some View {
    LinearGradient(stops: [.init(color: .black.opacity(0.08), location: 0), .init(color: .black, location: 1)],
                   startPoint: side == .top ? .top : .bottom, endPoint: side == .top ? .bottom : .top)
  }
}

private struct CappedScroll<Content: View>: View {
  let maxHeight: CGFloat
  @ViewBuilder let content: () -> Content
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      content()
        .background(GeometryReader { proxy in
          Color.clear.preference(key: CappedScrollHeight.self, value: proxy.size.height)
        })
    }
    .frame(height: min(max(height, 1), maxHeight))
    .onPreferenceChange(CappedScrollHeight.self) { height = $0 }
  }
}

private struct CappedScrollHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
