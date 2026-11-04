import AppKit
import DewCore
import UserNotifications

/// The person's answer to "Claude Code wants to control github.com".
enum AgentAnswer: String, CaseIterable {
  case once, session, always, deny
}

/// One open question: an agent (in one session), a site and what for, and the commands waiting for the answer.
@MainActor
final class AgentQuestion: Identifiable {
  let id = UUID()
  let agent: AgentIdentity
  let site: String
  let kind: AgentGrant.Kind
  fileprivate var waiters: [UUID: CheckedContinuation<AgentPermissions.Outcome, Never>] = [:]
  fileprivate var withdrawal: Task<Void, Never>?

  init(agent: AgentIdentity, site: String, kind: AgentGrant.Kind = .control) { self.agent = agent; self.site = site; self.kind = kind }

  /// "control github.com", "use tools from shop.example": the question's and the refusals' words.
  var wants: String { Self.wants(kind, site) }
  static func wants(_ kind: AgentGrant.Kind, _ site: String) -> String {
    kind == .tools ? "use tools from \(site)" : "control \(site)"
  }

  var isWaitedFor: Bool { !waiters.isEmpty }

  /// Whether an answer may outlive the question ("For this session", "Always", a remembered "Don't allow"): not for a
  /// caller with no lasting process (`AgentIdentity.SessionKind.none`), nor a page whose site can't be told.
  var allowsLastingAnswers: Bool { agent.sessionKind != .none && site != AgentSite.unloadedPage }

  /// Whether the person may allow the agent on every site from this question: where an answer may last, and only for
  /// "For this session" and "Always" (`AgentPermissionModalView`). Never for a site's tools.
  var allowsEverySite: Bool { allowsLastingAnswers && kind == .control }
}

/// Per-agent, per-site permission for `dew`. Commands that read
/// or act on a page's content ask here first (`DewCommands.requireAgentAccess`); the first time an agent touches a site,
/// Dew asks the person in the main window (`AgentPermissionModalView`), with a notification and a Dock bounce when Dew is
/// in the background, and the command waits up to `waitLimit` for the answer.
@MainActor
final class AgentPermissions {
  /// How long a command waits for the person. Under Claude Code's 2-minute default for a shell command, so the agent
  /// hears back, with a message, before its own limit stops the tool.
  static var waitLimit: TimeInterval = 60
  /// A question nobody waits for any more stays this long: agents with short limits (or a person away for a minute)
  /// can still get an answer, used when the agent tries again.
  static let openWithoutWaiters: TimeInterval = 120
  /// "Allow once" given after the agent stopped waiting: for its next command, within this.
  static let lateOnceLasts: TimeInterval = 600

  let store: AgentGrantStore
  /// Off in dev copies and test runs (`AppDelegate.startCommandLineControl`), so the suites' `dew` runs aren't asked about;
  /// `--agent-permissions=ask` turns it on there, and the permission E2E sets it for its tests. Always on in the real app.
  var asks: Bool
  /// Shows a question (the main window's question layer) and takes it away.
  var present: (AgentQuestion) -> Void = { _ in }
  var withdraw: (AgentQuestion) -> Void = { _ in }
  /// Whether to bounce the Dock and post a notification when Dew is in the background: the real app only, never a dev copy
  /// or a test run (`AppDelegate.startCommandLineControl`).
  var drawsAttention = true

  private(set) var questions: [AgentQuestion] = []

  init(store: AgentGrantStore, asks: Bool) {
    self.store = store
    self.asks = asks
  }

  var hasOpenQuestion: Bool { !questions.isEmpty }

  enum Outcome: Equatable {
    case allowed
    case denied
    /// The question went without an answer (a click beside it, signing out): not allowed this time, nothing kept.
    case closed
    case unanswered
  }

  /// Whether `agent` may read and act on `site` (or use its tools): what the person said before, or asks now and waits.
  /// `notice` tells the tool what it's waiting for.
  func access(for agent: AgentIdentity, site: String, kind: AgentGrant.Kind = .control, notice: (String) -> Void) async -> Outcome {
    guard asks else { return .allowed }
    switch store.access(for: agent, site: site, kind: kind) {
    case .allowed: return .allowed
    case .allowedOnce(let id):
      store.remove(id: id)
      return .allowed
    case .denied: return .denied
    case .ask: break
    }
    // Commands about the same agent, session and site share a question. Callers with no lasting process are one caller
    // per site to the person: a looping agent whose shell is gone doesn't stack card after card.
    let question = questions.first {
      $0.agent.key == agent.key && $0.site == site && $0.kind == kind
        && ($0.agent.session == agent.session || $0.agent.sessionKind == .none && agent.sessionKind == .none)
    } ?? open(agent, site, kind)
    notice("waiting for the person to let \(agent.name) \(AgentQuestion.wants(kind, site)): Dew is asking them (up to \(Int(Self.waitLimit)) s)")
    return await wait(on: question)
  }

  /// The person answered (the question's buttons, or its notification). `everySite`: "Every site" was chosen, for a
  /// "For this session" or "Always" (ignored for the others, and where the question doesn't offer it).
  func answer(_ question: AgentQuestion, _ answer: AgentAnswer, everySite: Bool = false) {
    guard questions.contains(where: { $0 === question }) else { return }
    let agent = question.agent
    let everySite = everySite && question.allowsEverySite && (answer == .session || answer == .always)
    func grant(_ scope: AgentGrant.Scope, allowed: Bool = true) {
      store.record(AgentGrant(agentKey: agent.key, agentName: agent.name, site: question.site, scope: scope, allowed: allowed,
                              kind: question.kind, everySite: everySite),
                   session: agent.session)
    }
    // A caller with no lasting process (`AgentIdentity.SessionKind.none`) gets no answer that outlives this question.
    let lasts = question.allowsLastingAnswers
    switch answer {
    case .always: if lasts { grant(.always) }
    case .session: if lasts { grant(.session(agent.session)) }
    case .deny: if lasts { grant(.session(agent.session), allowed: false) }
    // The commands waiting now go ahead; with none waiting, the next one does.
    case .once: if lasts && !question.isWaitedFor { grant(.once(agent.session, until: Date().addingTimeInterval(Self.lateOnceLasts))) }
    }
    let waiters = question.waiters
    question.waiters = [:]
    close(question)
    for waiter in waiters.values { waiter.resume(returning: answer == .deny ? .denied : .allowed) }
    // Other questions the answer now covers (the same agent asking about another site, answered with every site) go.
    for other in questions where store.access(for: other.agent, site: other.site, kind: other.kind) == .allowed {
      let waiters = other.waiters
      other.waiters = [:]
      close(other)
      for waiter in waiters.values { waiter.resume(returning: .allowed) }
    }
  }

  /// The question went without an answer (`ModalPresenter.answerDefault`): this time's commands are refused, and the
  /// next one asks again.
  func dismissed(_ question: AgentQuestion) {
    guard questions.contains(where: { $0 === question }) else { return }
    let waiters = question.waiters
    question.waiters = [:]
    close(question)
    for waiter in waiters.values { waiter.resume(returning: .closed) }
  }

  private func open(_ agent: AgentIdentity, _ site: String, _ kind: AgentGrant.Kind) -> AgentQuestion {
    let question = AgentQuestion(agent: agent, site: site, kind: kind)
    questions.append(question)
    present(question)
    if drawsAttention && !NSApp.isActive {
      NSApp.requestUserAttention(.informationalRequest)
      AgentPermissionNotification.post(for: question)
    }
    return question
  }

  private func close(_ question: AgentQuestion) {
    question.withdrawal?.cancel()
    questions.removeAll { $0 === question }
    withdraw(question)
    AgentPermissionNotification.remove(for: question)
  }

  /// Waits for the answer, up to `waitLimit`, or until the tool leaves (the command's task is cancelled).
  private func wait(on question: AgentQuestion) async -> Outcome {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
        guard !Task.isCancelled else { return continuation.resume(returning: .unanswered) }
        question.waiters[id] = continuation
        question.withdrawal?.cancel()
        question.withdrawal = nil
        Task { @MainActor [weak self, weak question] in
          try? await Task.sleep(for: .seconds(Self.waitLimit))
          if let question { self?.stopWaiting(id, on: question) }
        }
      }
    } onCancel: {
      Task { @MainActor [weak self, weak question] in
        if let question { self?.stopWaiting(id, on: question) }
      }
    }
  }

  private func stopWaiting(_ id: UUID, on question: AgentQuestion) {
    guard let waiter = question.waiters.removeValue(forKey: id) else { return }
    waiter.resume(returning: .unanswered)
    guard !question.isWaitedFor, questions.contains(where: { $0 === question }) else { return }
    question.withdrawal = Task { @MainActor [weak self, weak question] in
      try? await Task.sleep(for: .seconds(Self.openWithoutWaiters))
      guard !Task.isCancelled, let question, !question.isWaitedFor else { return }
      self?.close(question)
    }
  }
}

/// The question as a macOS notification, for a Dew in the background: clicking it brings Dew forward, where the
/// question is. Posted only where Dew may already notify (the real app, after the person allowed it for pages); Dew
/// never asks macOS for this itself, and doesn't take over the notification centre's delegate, which Chromium holds
/// for pages' notifications.
enum AgentPermissionNotification {
  static func identifier(_ question: AgentQuestion) -> String { "dew.agent-permission.\(question.id.uuidString)" }

  @MainActor static func post(for question: AgentQuestion) {
    guard Bundle.main.bundleIdentifier != nil else { return }
    let id = identifier(question)
    let title = "\(question.agent.name) wants to \(question.wants)"
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = "Open Dew to allow or deny it. It's waiting for you."
      content.userInfo = ["dewAgentPermission": true]
      center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
  }

  @MainActor static func remove(for question: AgentQuestion) {
    guard Bundle.main.bundleIdentifier != nil else { return }
    let id = identifier(question)
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
  }
}
