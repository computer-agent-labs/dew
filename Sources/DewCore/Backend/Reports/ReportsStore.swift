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
  @ObservationIgnored private var started = false

  public static let refreshInterval: TimeInterval = 60 * 60
  /// The first look after launch waits this long, for the check-in and sign-in to settle.
  public static let firstLook: TimeInterval = 20
  /// By the server's id for each report (`DewReport.key`), which doesn't change when an old report gets its code.
  /// Before codes it was `reports.noticed`, by number: left alone, so the first look after the update to codes takes
  /// what's there without a notice each.
  static let noticedKey = "reports.noticedIDs"

  public init(api: DewAPIClient, token: @escaping () -> String?, accountID: @escaping () -> String? = { nil }, defaults: UserDefaults) {
    self.api = api
    self.token = token
    self.accountID = accountID
    self.defaults = defaults
  }

  public func start() {
    started = true
    guard token() != nil else {
      loop?.cancel()
      loop = nil
      return
    }
    startLoop(delay: Self.firstLook)
  }

  private func startLoop(delay: TimeInterval) {
    loop?.cancel()
    loop = Task { [weak self] in
      if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
      while !Task.isCancelled {
        guard let self, self.token() != nil else {
          self?.loop = nil
          return
        }
        await self.refresh()
        do { try await Task.sleep(for: .seconds(Self.refreshInterval)) } catch { return }
      }
    }
  }

  public func stop() {
    started = false
    loop?.cancel()
    loop = nil
    onNotice = nil
  }

  /// Signed out: nothing to show (the list is the account's).
  public func clear() {
    reports = []
    unread = 0
    if token() == nil {
      loop?.cancel()
      loop = nil
    }
  }

  /// Looks at the server now. Errors keep the last list (the next look tries again).
  public func refresh() async {
    guard let token = token() else { clear(); return }
    if started, loop == nil { startLoop(delay: Self.refreshInterval) }
    guard let list = try? await api.reports(token: token) else { return }
    apply(list.tickets)
    quietFixes = nil
    lastRefresh = Date()
  }

  /// Sends a report; the list has it at once.
  public func send(_ submission: DewReportSubmission) async throws -> DewReport {
    guard let token = token() else { throw DewAPIError.http(status: 401, message: "Sign in to send a report.") }
    let report = try await api.sendReport(submission, token: token)
    Analytics.capture(.reportSent(kind: submission.kind.rawValue))
    drafts[submission.kind] = nil
    noticed[report.key] = report.updatedAt
    apply([report] + reports.filter { $0.key != report.key })
    return report
  }

  /// One report and its thread; reading it counts as seeing what changed.
  public func thread(_ code: String) async throws -> DewAPIClient.ReportThread {
    guard let token = token() else { throw DewAPIError.http(status: 401, message: "Sign in to see your reports.") }
    var thread = try await api.report(ref(code), token: token)
    if thread.ticket.unread, let seen = try? await api.markReportSeen(thread.ticket.ref, token: token) { thread.ticket = seen }
    update(thread.ticket)
    return thread
  }

  public func reply(_ code: String, text: String) async throws -> DewAPIClient.ReportThread {
    guard let token = token() else { throw DewAPIError.http(status: 401, message: "Sign in to answer.") }
    let thread = try await api.replyToReport(ref(code), text: text, token: token)
    update(thread.ticket)
    return thread
  }

  public func deleteAttachments(_ code: String) async throws -> DewReport {
    guard let token = token() else { throw DewAPIError.http(status: 401, message: "Sign in to change your reports.") }
    let report = try await api.deleteReportAttachments(ref(code), token: token)
    update(report)
    return report
  }

  // MARK: Keeping the list

  private func update(_ report: DewReport) {
    noticed[report.key] = max(noticed[report.key] ?? 0, report.updatedAt)
    apply(reports.map { $0.key == report.key ? report : $0 })
  }

  /// A report named by the code the person sees, in the server's routes: its number while it has no code yet.
  private func ref(_ code: String) -> String {
    reports.first { $0.code == code }?.ref ?? code
  }

  /// Fixes in these builds raise no notice in the next look that answers: What's new lists them (after an update, from
  /// the build the person came from to this one), so a toast at the same moment would say it twice. Spent by that one
  /// look (and cleared when What's new closes), so a fix marked later still gets its toast.
  public var quietFixes: ClosedRange<Int>?

  /// The new list; a notice for each unread report that changed since it was last noticed.
  func apply(_ list: [DewReport]) {
    var seen = noticed
    let firstLook = defaults.object(forKey: noticedKey) == nil
    for report in list where report.unread && report.updatedAt > (seen[report.key] ?? 0) {
      // The first look on this Mac (a new install, or a Mac just signed in) takes what's there without a notice each.
      let listedInWhatsNew = report.status == .fixed && report.fixedInBuild.map { quietFixes?.contains($0) ?? false } ?? false
      if !firstLook, !listedInWhatsNew { onNotice?(report) }
      seen[report.key] = report.updatedAt
    }
    for report in list where seen[report.key] == nil { seen[report.key] = report.updatedAt }
    noticed = seen
    reports = list.sorted { $0.updatedAt > $1.updatedAt }
    unread = reports.filter(\.unread).count
  }

  /// After an update whose releases had no notes (What's new didn't open by itself): once the person is free (`ready`:
  /// not onboarding, signed in, no modal up), a look at their reports with the fixes in `since+1…build` quiet, then
  /// What's new with just those (`present`) if there are any. A look that doesn't answer lifts the quiet (the next look
  /// toasts them instead); fixes found while a modal came up wait for it to close, for `attempts` waits of their own.
  /// Gives up after `attempts` waits (2 s each: an hour) each time, the quiet lifted; fixes found and not shown then get
  /// their toasts after all. Whether What's new opened.
  @discardableResult
  public func presentFixes(since: Int, build: Int, ready: @MainActor () -> Bool, present: @MainActor () -> Void,
                           attempts: Int = 1_800, wait: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(2)) }) async -> Bool {
    var left = attempts
    func waitUntilReady() async -> Bool {
      defer { left = attempts }
      while !ready() {
        guard left > 0 else { return false }
        left -= 1
        await wait()
      }
      return true
    }
    guard await waitUntilReady() else { return false }
    let before = lastRefresh
    quietFixes = (since + 1)...build
    await refresh()
    guard lastRefresh != before else {
      quietFixes = nil
      return false
    }
    // (A look that answered has lifted the quiet already.)
    let fixed = DewFixedReports.shown(reports, after: since, currentBuild: build)
    guard !fixed.isEmpty else { return false }
    guard await waitUntilReady() else {
      // Quieted by the look, and never shown: the toasts they'd have had.
      for report in fixed.problems + fixed.ideas { onNotice?(report) }
      return false
    }
    present()
    return true
  }

  /// Where the signed-in account's `noticed` is kept.
  private var noticedKey: String { accountID().map { "\(Self.noticedKey).\($0)" } ?? Self.noticedKey }

  /// The change time of each report already noticed, by `DewReport.key` (kept with the account's settings, per account).
  private var noticed: [String: Double] {
    get { defaults.dictionary(forKey: noticedKey) as? [String: Double] ?? [:] }
    set { defaults.set(newValue, forKey: noticedKey) }
  }

  /// What the notice says about a report that changed.
  public static func noticeTitle(_ report: DewReport, currentBuild: Int?) -> String {
    switch report.status {
    case .needsInfo: return "The Dew team has a question"
    case .fixed:
      // "Fixed in 0.0.41: Pages go blank", the person's own words for which report it is.
      return "\(report.statusTitle(currentBuild: currentBuild)): \(report.title)"
    default: return "\(report.code): \(report.statusTitle(currentBuild: currentBuild))"
    }
  }
}
