import AppKit
import DewCore
import SwiftUI

// Help's reports: the send sheet for a problem or an idea, which shows everything that
// goes with it before it's sent, and Your reports, the list and each report's thread with the Dew team. No AI: it works
// with Settings › AI off.

/// `.report`: "Report a problem" / "Suggest an idea".
struct ReportSheetView: View {
  let request: ReportRequest
  @Environment(\.commandEnvironment) private var env
  @Environment(Palette.self) private var palette
  @State private var text = ""
  @State private var crash: ReportCrashAttachment?
  @State private var includeCrash = false
  @State private var sending = false
  @State private var error: String?
  @FocusState private var editorFocused: Bool
  private let details = ReportDetails.current()

  private var isProblem: Bool { request.kind == .problem }
  private var backend: DewBackend? { env?.backend }
  private var signedIn: Bool { backend?.account.isSignedIn == true }
  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  /// Counted as the server counts (UTF-16).
  private var length: Int { DewReportLimits.length(trimmed) }
  private var canSend: Bool { signedIn && !sending && !trimmed.isEmpty && length <= DewReportLimits.text }

  var body: some View {
    ModalDialogView(title: isProblem ? "Report a problem" : "Suggest an idea",
                    icon: .symbol(isProblem ? "exclamationmark.bubble.fill" : "lightbulb.fill"),
                    text: isProblem ? "Say what happened and what you expected. The Dew team reads every report."
                                    : "Say what you'd like Dew to do, and why. The Dew team reads every idea.",
                    style: .wide) {
      VStack(alignment: .leading, spacing: 16) {
        editor
        sentList
        if let error {
          Text(error).font(.callout).foregroundColor(.alert).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("report.error")
        }
        buttons
      }
    }
    .onAppear(perform: load)
    .onDisappear(perform: ReportSheetView.removePreview)
    .onChange(of: text) { _, value in ReportSheetView.drafts[request.kind] = value }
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
    .frame(height: 130)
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
      Text("Sent with it").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
      ReportSentRow(icon: "app.badge", title: "Dew \(details.app.version)")
      ReportSentRow(icon: "laptopcomputer", title: details.macLine)
      if isProblem, let crash {
        HStack(spacing: 8) {
          Toggle(isOn: $includeCrash) {
            Text(crashTitle(crash)).lineLimit(1)
          }
          .toggleStyle(.checkbox)
          .disabled(crash.tooLarge)
          .accessibilityIdentifier("report.includeCrash")
          .e2eFrame("report.includeCrash")
          // What's sent, not the original: a copy with the redactions, shown in Finder.
          Button("Show") { ReportSheetView.showRedacted(crash) }
            .buttonStyle(.link)
            .accessibilityIdentifier("report.showCrash")
        }
        Text(crash.tooLarge ? "It's too large to send." : "Your name and folders are taken out before it's sent.")
          .font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
      }
    }
    .font(.callout)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("report.sent")
  }

  private func crashTitle(_ crash: ReportCrashAttachment) -> String {
    let when = crash.time.formatted(date: .abbreviated, time: .shortened)
    let size = ByteCountFormatter.string(fromByteCount: Int64(crash.bytes), countStyle: .file)
    return "Dew's crash report from \(when) (\(size))"
  }

  @ViewBuilder private var buttons: some View {
    HStack(spacing: 8) {
      if signedIn {
        Button { send() } label: {
          HStack(spacing: 6) {
            Text(sending ? "Sending…" : "Send")
            KeycapView(token: "command", size: 17, style: .actionButton(.mainAction))
            KeycapView(token: "return", size: 17, style: .actionButton(.mainAction))
          }
        }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!canSend)
        .accessibilityIdentifier("report.send")
        .e2eFrame("report.send")
      } else {
        Button("Sign in to send") { env?.modals.present(.signIn) }
          .buttonStyle(ActionButtonStyle(.mainAction))
          .accessibilityIdentifier("report.signIn")
        Text("What you wrote stays here until you do.").font(.callout).foregroundStyle(.secondary)
      }
      Spacer()
      Button("Cancel") { env?.modals.dismiss() }
        .buttonStyle(ActionButtonStyle(.cancelAction))
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("report.cancel")
    }
  }

  private func load() {
    text = ReportSheetView.drafts[request.kind] ?? ""
    editorFocused = true
    guard isProblem else { return }
    let path = request.crashReportPath
    let fromNote = request.fromCrashNote
    let appName = Bundle.main.executableURL?.lastPathComponent ?? "Dew"
    let bundleID = Bundle.main.bundleIdentifier ?? "com.dewbrowser.macos"
    let directories = ReportSheetView.crashDirectories
    Task {
      let found = await Task.detached(priority: .userInitiated) {
        ReportCrashAttachment.find(path: path, in: directories, appName: appName, appBundleID: bundleID)
      }.value
      crash = found
      // Ticked only for the note's own report: a page crash has none, and Dew's latest crash may be another one.
      let own = path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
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
    NSWorkspace.shared.activateFileViewerSelecting([file])
  }

  /// What the person wrote, by kind, kept until it's sent (this build's backend keeps no reports of its own).
  static var drafts: [DewReportKind: String] = [:]

  /// Where Dew's crash reports are looked for (E2E points it at a made-up folder).
  static var crashDirectories: [URL] = ReportCrashAttachment.crashDirectories

  private func send() {
    guard canSend, let backend, let token = backend.account.token else { return }
    let submission = DewReportSubmission(
      kind: request.kind, text: trimmed, app: details.app, mac: details.mac,
      crashReport: includeCrash ? crash.map { .init(name: $0.name, text: $0.redacted) } : nil)
    sending = true
    error = nil
    let env = self.env
    Task {
      do {
        let report = try await backend.api.sendReport(submission, token: token)
        ReportSheetView.drafts[submission.kind] = nil
        env?.modals.dismiss()
        backend.toast?("\(report.kind == .idea ? "Idea" : "Report") sent: \(report.reference)", "Follow it in Help › Your reports.", "checkmark.circle.fill", false)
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
  let number: Int?
  @Environment(\.commandEnvironment) private var env
  @State private var open: Int?
  @State private var loading = true

  @State private var reports: [DewReport] = []

  var body: some View {
    Group {
      if let open {
        ReportThreadView(number: open) { self.open = nil }
      } else {
        list
      }
    }
    .onAppear {
      open = number
      Task {
        // This build's backend keeps no reports of its own: the list comes from the server each time it opens.
        if let backend = env?.backend, backend.account.isSignedIn, let token = backend.account.token,
           let list = try? await backend.api.reports(token: token) {
          reports = list.tickets.sorted { $0.updatedAt > $1.updatedAt }
        }
        loading = false
      }
    }
  }

  private var list: some View {
    ModalDialogView(title: "Your reports", icon: .symbol("tray.full.fill"),
                    text: "What you've sent, and what the Dew team says. Open one to read it or answer.",
                    style: .wide) {
      VStack(alignment: .leading, spacing: 14) {
        if env?.backend?.account.isSignedIn != true {
          Text("Sign in to see your reports.").foregroundStyle(.secondary)
        } else if !reports.isEmpty {
          CappedScroll(maxHeight: 330) {
            VStack(spacing: 2) {
              ForEach(reports) { report in
                ReportRow(report: report) { open = report.number }
              }
            }
          }
        } else {
          Text(loading ? "Looking…" : "Nothing sent yet. Report a problem or suggest an idea, and it shows here.")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("reports.empty")
        }
        HStack(spacing: 8) {
          Button("Report a problem") { env?.modals.present(.report(ReportRequest(kind: .problem))) }
            .buttonStyle(ActionButtonStyle(.secondaryAction))
          Button("Suggest an idea") { env?.modals.present(.report(ReportRequest(kind: .idea))) }
            .buttonStyle(ActionButtonStyle(.secondaryAction))
          Spacer()
          Button("Done") { env?.modals.dismiss() }
            .buttonStyle(ActionButtonStyle(.cancelAction))
            .keyboardShortcut(.cancelAction)
        }
      }
    }
    .accessibilityIdentifier("reports.list")
  }
}

private struct ReportRow: View {
  /// This build's number, from Info.plist.
  static var currentBuild: Int? { (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init) }

  let report: DewReport
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(alignment: .top, spacing: 10) {
        Circle().fill(report.unread ? Color.accentColor : .clear).frame(width: 7, height: 7).padding(.top, 6)
        VStack(alignment: .leading, spacing: 2) {
          Text(report.title).lineLimit(1).font(.body.weight(report.unread ? .semibold : .regular))
          Text("\(report.reference) · \(report.statusTitle(currentBuild: Self.currentBuild)) · \(report.updated.formatted(.relative(presentation: .named)))")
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
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityIdentifier("reports.row.\(report.number)")
    .e2eFrame("reports.row.\(report.number)")
  }
}

/// One report: its status in the person's words, what they wrote, the thread, and a field to answer.
private struct ReportThreadView: View {
  let number: Int
  let back: () -> Void
  @Environment(\.commandEnvironment) private var env
  @State private var thread: DewAPIClient.ReportThread?
  @State private var reply = ""
  @State private var sending = false
  @State private var error: String?

  private var api: DewAPIClient? { env?.backend?.api }
  private var token: String? { env?.backend?.account.isSignedIn == true ? env?.backend?.account.token : nil }
  private var report: DewReport? { thread?.ticket }
  private var trimmed: String { reply.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    ModalDialogView(title: report?.title ?? "DEW-\(number)",
                    icon: .symbol(report?.kind == .idea ? "lightbulb.fill" : "exclamationmark.bubble.fill"),
                    style: .wide) {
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
            .buttonStyle(ActionButtonStyle(.secondaryAction))
            .accessibilityIdentifier("report.thread.back")
          Spacer()
          Button("Done") { env?.modals.dismiss() }
            .buttonStyle(ActionButtonStyle(.cancelAction))
            .keyboardShortcut(.cancelAction)
        }
      }
    }
    .accessibilityIdentifier("report.thread")
    .task { await load() }
  }

  private func status(_ report: DewReport) -> some View {
    let build = ReportRow.currentBuild
    return VStack(alignment: .leading, spacing: 2) {
      Text("\(report.reference) · \(report.statusTitle(currentBuild: build))").font(.body.weight(.semibold))
        .accessibilityIdentifier("report.thread.status")
      Text(report.statusDetail(currentBuild: build)).font(.callout).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func attachments(_ report: DewReport) -> some View {
    if let crash = report.attachments.first(where: { $0.kind == "crash" }) {
      HStack(spacing: 8) {
        Image(systemName: "paperclip").foregroundStyle(.secondary)
        Text("Crash report sent (\(ByteCountFormatter.string(fromByteCount: Int64(crash.bytes), countStyle: .file)))")
        Button("Delete it") { deleteAttachments() }.buttonStyle(.link)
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
        .buttonStyle(ActionButtonStyle(.mainAction))
        .disabled(sending || trimmed.isEmpty || DewReportLimits.length(trimmed) > DewReportLimits.reply)
        .accessibilityIdentifier("report.thread.send")
    }
  }

  private func load() async {
    guard let api, let token = token else { return }
    do {
      var thread = try await api.report(number, token: token)
      // Reading it counts as seeing what changed.
      if thread.ticket.unread, let seen = try? await api.markReportSeen(number, token: token) { thread.ticket = seen }
      self.thread = thread
    } catch {
      self.error = DewAPIError.from(error).errorDescription
    }
  }

  private func send() {
    guard let api, let token = token, !sending, !trimmed.isEmpty else { return }
    sending = true
    error = nil
    let text = trimmed
    Task {
      do {
        thread = try await api.replyToReport(number, text: text, token: token)
        reply = ""
      } catch {
        self.error = DewAPIError.from(error).errorDescription
      }
      sending = false
    }
  }

  private func deleteAttachments() {
    guard let api, let token = token else { return }
    Task {
      do {
        let updated = try await api.deleteReportAttachments(number, token: token)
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
