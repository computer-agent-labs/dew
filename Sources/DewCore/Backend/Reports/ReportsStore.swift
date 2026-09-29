import Foundation
import Observation

/// The person's reports: the list Help › Your reports shows, kept fresh by a look at the
/// server at launch and every hour (the updater's rhythm), after signing in, and after anything is sent; signing out
/// empties it. A report that changed since the last look (a status, the team's reply) and hasn't been seen raises one
/// notice (`onNotice`), once per change, so a restart doesn't repeat it. What was noticed is kept per account, so another
/// account signing in on this Mac starts quiet. Nothing here uses AI: it works with Settings › AI off.
@MainActor
@Observable
public final class ReportsStore {
  public private(set) var reports: [DewReport] = []
  public private(set) var unread = 0
  /// The last look's time, nil before the first.
  public private(set) var lastRefresh: Date?
  /// What the person was writing in the send sheet, kept until it's sent (closing the sheet, or signing in, keeps it).
  public var drafts: [DewReportKind: String] = [:]

  /// A report changed for the person (the app posts a toast).
  @ObservationIgnored public var onNotice: ((DewReport) -> Void)?

  @ObservationIgnored private let api: DewAPIClient
  @ObservationIgnored private let token: () -> String?
  /// The signed-in account's id, which `noticed` is kept under.
  @ObservationIgnored private let accountID: () -> String?
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var loop: Task<Void, Never>?

  public static let refreshInterval: TimeInterval = 60 * 60
  /// The first look after launch waits this long, for the check-in and sign-in to settle.
  public static let firstLook: TimeInterval = 20
  static let noticedKey = "reports.noticed"

  public init(api: DewAPIClient, token: @escaping () -> String?, accountID: @escaping () -> String? = { nil }, defaults: UserDefaults) {
    self.api = api
    self.token = token
    self.accountID = accountID
    self.defaults = defaults
  }

  public func start() {
    loop?.cancel()
    loop = Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.firstLook))
      while !Task.isCancelled {
        await self?.refresh()
        do { try await Task.sleep(for: .seconds(Self.refreshInterval)) } catch { return }
      }
    }
  }

  public func stop() {
    loop?.cancel()
    loop = nil
    onNotice = nil
  }

  /// Signed out: nothing to show (the list is the account's).
  public func clear() {
    reports = []
    unread = 0
  }

  /// Looks at the server now. Errors keep the last list (the next look tries again).
  public func refresh() async {
    guard let token = token() else { clear(); return }
    guard let list = try? await api.reports(token: token) else { return }
    apply(list.tickets)
    lastRefresh = Date()
  }

  /// Sends a report; the list has it at once.
  public func send(_ submission: DewReportSubmission) async throws -> DewReport {
    guard let token = token() else { throw DewAPIError.http(status: 401, message: "Sign in to send a report.") }
    let report = try await api.sendReport(submission, token: token)
    drafts[submission.kind] = nil
    noticed[report.number] = report.updatedAt
    apply([report] + reports.filter { $0.number != report.number })
    return report
  }

  /// One report and its thread; reading it counts as seeing what changed.
  public func thread(_ number: Int) async throws -> DewAPIClient.ReportThread {
    guard let token = token() else { throw DewAPIError.http(status: 401, message: "Sign in to see your reports.") }
    var thread = try await api.report(number, token: token)
    if thread.ticket.unread, let seen = try? await api.markReportSeen(number, token: token) { thread.ticket = seen }
    update(thread.ticket)
    return thread
  }

  public func reply(_ number: Int, text: String) async throws -> DewAPIClient.ReportThread {
    guard let token = token() else { throw DewAPIError.http(status: 401, message: "Sign in to answer.") }
    let thread = try await api.replyToReport(number, text: text, token: token)
    update(thread.ticket)
    return thread
  }

  public func deleteAttachments(_ number: Int) async throws -> DewReport {
    guard let token = token() else { throw DewAPIError.http(status: 401, message: "Sign in to change your reports.") }
    let report = try await api.deleteReportAttachments(number, token: token)
    update(report)
    return report
  }

  // MARK: Keeping the list

  private func update(_ report: DewReport) {
    noticed[report.number] = max(noticed[report.number] ?? 0, report.updatedAt)
    apply(reports.map { $0.number == report.number ? report : $0 })
  }

  /// The new list; a notice for each unread report that changed since it was last noticed.
  func apply(_ list: [DewReport]) {
    var seen = noticed
    let firstLook = defaults.object(forKey: noticedKey) == nil
    for report in list where report.unread && report.updatedAt > (seen[report.number] ?? 0) {
      // The first look on this Mac (a new install, or a Mac just signed in) takes what's there without a notice each.
      if !firstLook { onNotice?(report) }
      seen[report.number] = report.updatedAt
    }
    for report in list where seen[report.number] == nil { seen[report.number] = report.updatedAt }
    noticed = seen
    reports = list.sorted { $0.updatedAt > $1.updatedAt }
    unread = reports.filter(\.unread).count
  }

  /// Where the signed-in account's `noticed` is kept.
  private var noticedKey: String { accountID().map { "\(Self.noticedKey).\($0)" } ?? Self.noticedKey }

  /// The change time of each report already noticed, by number (kept with the account's settings, per account).
  private var noticed: [Int: Double] {
    get {
      let stored = defaults.dictionary(forKey: noticedKey) as? [String: Double] ?? [:]
      return Dictionary(stored.compactMap { key, value in Int(key).map { ($0, value) } }, uniquingKeysWith: max)
    }
    set { defaults.set(Dictionary(uniqueKeysWithValues: newValue.map { (String($0.key), $0.value) }), forKey: noticedKey) }
  }

  /// What the notice says about a report that changed.
  public static func noticeTitle(_ report: DewReport, currentBuild: Int?) -> String {
    switch report.status {
    case .needsInfo: return "The Dew team has a question"
    case .fixed: return "Fixed: \(report.title)"
    default: return "\(report.reference): \(report.statusTitle(currentBuild: currentBuild))"
    }
  }
}
