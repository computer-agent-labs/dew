import SwiftUI

/// Settings › AI › Hindsight: the switch, what kinds of sites are added, how long text is
/// kept, the space it takes, and Delete everything. Turning it off, a shorter keep period and Delete everything say what
/// goes before it goes.
struct HindsightPreferencesGroup: View {
  let hindsight: any HindsightControlling
  /// History's keys as hints show them ("⌘Y"); nil when it has none.
  var historyKeys: String?

  @State private var usage: (pages: Int, bytes: Int)?
  @State private var confirm: Confirmation?
  @State private var revision = 0

  enum Confirmation: Identifiable {
    case turnOff(pages: Int)
    case deleteEverything(pages: Int)
    case keep(months: Int?, deletes: Int)
    case deleteLocked(bytes: Int)
    var id: String {
      switch self {
      case .deleteLocked: return "locked"
      case .turnOff: return "off"
      case .deleteEverything: return "delete"
      case .keep(let months, _): return "keep-\(months ?? -1)"
      }
    }
  }

  private var settings: HindsightSettings { hindsight.preferences.settings }

  /// The keep periods offered; nil is Dew's default (a year today).
  static let keepChoices: [(months: Int?, title: String)] = [
    (3, "3 months"), (6, "6 months"), (nil, "A year"), (24, "2 years"), (0, "Always"),
  ]

  static let kinds: [(kind: HindsightCategory, title: String, subtitle: String)] = [
    (.mail, "Mail", "Gmail, Outlook, iCloud Mail and other webmail."),
    (.chat, "Chat", "Slack, Discord, WhatsApp, Messenger, Teams and other chats."),
    (.banking, "Banking", "Banks, cards, brokerages and payments."),
    (.health, "Health", "Patient portals, lab results and health records."),
  ]

  var body: some View {
    let _ = revision
    SettingsGroup("Hindsight", footer: settings.isOn
                  ? "Dew keeps the text of pages you read for 10 seconds or more. Never private pages, incognito workspaces, "
                    + "pages with a password or card field, or what agents browse. Kept on this Mac."
                  : "Search a page's words in \(ShortcutSentences.history(keys: historyKeys)) once it's on. Kept on this Mac.") {
      SettingsToggle("Hindsight", subtitle: "Find pages you've read by what they said. Kept on this Mac.", id: "Hindsight",
                     isOn: Binding(get: { settings.isOn }, set: { on in
                       if on { hindsight.turnOn(); revision += 1; refresh() } else { askToTurnOff() }
                     }))
        .e2eFrame("preferences.hindsight.switch")
      if settings.isOn {
        SettingsPicker("Keep pages for", subtitle: "Older text is deleted. A shorter time deletes it now.", id: "Hindsight keep",
                       selection: Binding(get: { settings.keepMonths ?? -1 }, set: { choose($0 < 0 ? nil : $0) }),
                       choices: Self.keepChoices.map { DewChoice($0.title, $0.months ?? -1) })
        ForEach(Self.kinds, id: \.kind) { item in
          SettingsToggle("Also keep \(item.title.lowercased())", subtitle: item.subtitle + " When you ask Dew about one, the passages it uses go to Dew Agent.", id: "Hindsight \(item.kind.rawValue)",
                         isOn: Binding(get: { settings.alsoKeep.contains(item.kind) },
                                       set: { hindsight.setAlsoKeep(item.kind, $0); revision += 1 }))
        }
        if let until = settings.pausedUntil, settings.isPaused() {
          SettingsRow("Paused", subtitle: Self.pausedText(until)) {
            SettingsButton("Resume", id: "hindsight.resume") { hindsight.pause(until: nil); revision += 1 }
          }
        }
        HindsightSkippedSitesRow(sites: settings.excludedSites.sorted()) { site in hindsight.include(site: site); revision += 1 }
          .settingsSearchAnchor(title: "Sites it skips")
        SettingsRow("Export as Markdown", subtitle: "A file for each page, for Obsidian, Logseq or any notes folder.") {
          SettingsButton("Export…", id: "hindsight.export") { hindsight.exportMarkdown() }
        }
        SettingsRow("On this Mac", subtitle: usageText) {
          SettingsButton("Delete everything", id: "hindsight.deleteEverything") {
            Task { confirm = .deleteEverything(pages: await hindsight.usage().pages) }
          }
        }
        .e2eFrame("preferences.hindsight.usage")
      }
      if settings.isOn, let problem = hindsight.status.keyProblem {
        // The Keychain didn't give the key. Locked: Dew asks again on its own once it's unlocked. Refused: only Try again.
        SettingsRow("Can't reach its key", subtitle: problem == .refused
                    ? "The Keychain didn't give Dew Hindsight's key, so nothing is kept for now. Try again asks the Keychain."
                    : "The Keychain didn't give Dew Hindsight's key, so nothing is kept for now. "
                      + "Dew tries again when you come back to it. Try again asks the Keychain.") {
          SettingsButton("Try again", id: "hindsight.retryKey") { hindsight.retryKey() }
        }
          .e2eFrame("preferences.hindsight.keyUnreachable")
      }
      let locked = hindsight.status.lockedCopies
      if let newest = locked.last {
        // A file no key opened, set aside rather than deleted (`HindsightOpening`); the newest copy's day bounds them all.
        SettingsRow("Locked pages", subtitle: "Hindsight couldn't unlock what it kept before \(newest.day.formatted(date: .abbreviated, time: .omitted)). "
                    + "It stays on this Mac, unreadable, until you delete it.") {
          SettingsButton("Delete…", id: "hindsight.deleteLocked") { confirm = .deleteLocked(bytes: locked.reduce(0) { $0 + $1.bytes }) }
        }
        .e2eFrame("preferences.hindsight.locked")
      }
    }
    .task(id: settings.isOn) { refresh() }
    .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                        presenting: confirm) { item in
      switch item {
      case .turnOff:
        Button("Turn off and delete", role: .destructive) { Task { await hindsight.turnOff(); revision += 1; refresh() } }
      case .deleteEverything:
        Button("Delete everything", role: .destructive) { Task { await hindsight.deleteEverything(); refresh() } }
      case .keep(let months, _):
        Button("Delete them", role: .destructive) { hindsight.setKeepMonths(months); revision += 1; refreshSoon() }
      case .deleteLocked:
        Button("Delete", role: .destructive) { hindsight.deleteLockedCopies(); refresh() }
      }
      Button("Cancel", role: .cancel) {}
    } message: { item in
      Text(confirmMessage(item))
    }
  }

  /// "Nothing is kept until you resume.", "… until tomorrow.", "… until 4:30 PM."
  static func pausedText(_ until: Date, calendar: Calendar = .current) -> String {
    if until == .distantFuture { return "Nothing is kept until you resume." }
    if calendar.isDateInTomorrow(until), until == calendar.startOfDay(for: until) { return "Nothing is kept until tomorrow." }
    if !calendar.isDateInToday(until) { return "Nothing is kept until \(until.formatted(date: .abbreviated, time: .shortened))." }
    return "Nothing is kept until \(until.formatted(date: .omitted, time: .shortened))."
  }

  private var usageText: String {
    guard let usage else { return "Counting…" }
    if usage.pages == 0 { return "Nothing kept yet. Pages are kept once you've read them for 10 seconds." }
    let size = ByteCountFormatter.string(fromByteCount: Int64(usage.bytes), countStyle: .file)
    return "\(usage.pages) \(usage.pages == 1 ? "page" : "pages"), \(size)."
  }

  private var confirmTitle: String {
    switch confirm {
    case .turnOff: return "Turn off Hindsight?"
    case .deleteEverything: return "Delete everything Hindsight kept?"
    case .keep: return "Delete older pages?"
    case .deleteLocked: return "Delete the locked pages?"
    case nil: return ""
    }
  }

  private func confirmMessage(_ item: Confirmation) -> String {
    switch item {
    case .turnOff(let pages):
      return pages == 0 ? "Nothing is kept yet. History stays." : "Dew deletes the text of \(pages) \(pages == 1 ? "page" : "pages") it kept. History stays."
    case .deleteEverything(let pages):
      return "Dew deletes the text of \(pages) \(pages == 1 ? "page" : "pages"). History stays, and Hindsight keeps pages you read from now on."
    case .keep(_, let deletes):
      return "Dew deletes the text of \(deletes) \(deletes == 1 ? "page" : "pages") read before then. History stays."
    case .deleteLocked(let bytes):
      return "Dew deletes the copy it couldn't unlock (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))). History stays."
    }
  }

  private func askToTurnOff() {
    Task {
      let pages = await hindsight.usage().pages
      if pages == 0 { await hindsight.turnOff(); revision += 1; refresh() } else { confirm = .turnOff(pages: pages) }
    }
  }

  /// A new keep period: at once when it deletes nothing, else after asking.
  private func choose(_ months: Int?) {
    Task {
      let deletes = await hindsight.wouldDelete(keepMonths: months)
      if deletes == 0 { hindsight.setKeepMonths(months); revision += 1 } else { confirm = .keep(months: months, deletes: deletes) }
    }
  }

  private func refresh() {
    Task { usage = await hindsight.usage() }
  }

  /// After a prune, which runs in the background.
  private func refreshSoon() {
    Task {
      try? await Task.sleep(nanoseconds: 300_000_000)
      usage = await hindsight.usage()
    }
  }
}

/// The sites Hindsight skips ("Don't keep this site"), each with a button that keeps it again.
private struct HindsightSkippedSitesRow: View {
  let sites: [String]
  let keepAgain: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SettingsRowText(title: "Sites it skips",
                      subtitle: sites.isEmpty ? "None. Run “Don't keep this site in Hindsight” on a page to add its site."
                                              : "Nothing of these is kept. Remove one to keep it again.")
      if !sites.isEmpty {
        HStack(spacing: 6) {
          ForEach(sites, id: \.self) { site in
            HStack(spacing: 4) {
              Text(site).font(SettingsMetrics.subtitleFont)
              Button { keepAgain(site) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.dewPlain)
                .foregroundColor(.secondary)
                .accessibilityLabel("Keep \(site) again")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.08), in: Capsule())
          }
        }
      }
    }
    .settingsRowPadding()
    .e2eFrame("preferences.hindsight.skippedSites")
  }
}
