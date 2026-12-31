import Foundation

/// A login Dew can't tell was sent: a button beside its form's submit button was pressed (`PasswordsPageMessage.Sent`),
/// a Cancel, a Show, or on some sites the sign-in itself. Dew asks nothing. The title bar's key button offers it for
/// `unsureLoginLifetime`, in an app that has one (`offersUnsureLogins`). It's in memory only, and erased when it's
/// offered, when the page really sends a login, when its time is up, when the page closes, and when Dew stops being the
/// password manager.
extension PasswordsController {
  struct UnsureLogin: Equatable {
    /// The host of the frame it was typed in: new or an update is worked out again when it's offered.
    var frameHost: String
    var login: PendingSave
    var until: Date
  }

  /// As long as a username is remembered between a sign-in's steps (`recentUsername`).
  static let unsureLoginLifetime: TimeInterval = 600

  /// `pending`: what saving it would do; nil, nothing to save.
  func holdUnsureLogin(tabID: UUID, frameHost: String, _ pending: PendingSave?) {
    guard offersUnsureLogins, let pending, !isDeclined(pending, tabID: tabID), pendingSaves[tabID] != pending else { return }
    keepUnsureLogin(UnsureLogin(frameHost: frameHost, login: pending, until: now().addingTimeInterval(Self.unsureLoginLifetime)), tabID: tabID)
  }

  private func keepUnsureLogin(_ unsure: UnsureLogin, tabID: UUID) {
    unsureExpiries[tabID]?.cancel()
    unsureLogins[tabID] = unsure
    let left = unsure.until.timeIntervalSince(now())
    unsureExpiries[tabID] = Task { @MainActor [weak self, sleep] in
      await sleep(.seconds(left))
      guard !Task.isCancelled else { return }
      self?.forgetUnsureLogin(tabID: tabID)
    }
  }

  func forgetUnsureLogin(tabID: UUID) {
    unsureExpiries.removeValue(forKey: tabID)?.cancel()
    if unsureLogins[tabID] != nil { unsureLogins[tabID] = nil }
  }

  func moveUnsureLogin(from tabID: UUID, to successor: UUID) {
    guard let unsure = unsureLogins[tabID] else { return }
    forgetUnsureLogin(tabID: tabID)
    keepUnsureLogin(unsure, tabID: successor)
  }

  /// Whether the page's key button has a login to offer that may not have been sent.
  public func hasUnsureLogin(tabID: UUID) -> Bool {
    unsureLogins[tabID].map { now() < $0.until } ?? false
  }

  /// The key button was pressed: the login goes the way a sent one does (`offerSave`), which asks. False when there's
  /// none, or it has been saved since.
  public func offerUnsureLogin(tabID: UUID) -> Bool {
    guard hasUnsureLogin(tabID: tabID), let unsure = unsureLogins[tabID] else { return false }
    forgetUnsureLogin(tabID: tabID)
    forgetWaitingLogin(tabID: tabID)
    guard var pending = pendingSave(frameHost: unsure.frameHost, username: unsure.login.username, password: unsure.login.password) else { return false }
    pending.overPlainHTTP = unsure.login.overPlainHTTP
    offerSave(tabID: tabID, pending)
    return true
  }
}

/// A login that was sent, kept until the page shows what came of it: "Save password?" asks once it worked, never for a
/// mistyped one. The page script says what the page asks for next (`PasswordsPageMessage.After`), the app when it loads
/// another:
/// - its form went, and no login form shows on the page or the one after it: it worked, and Dew asks (`ask`);
/// - the same form shows again on a new page: it failed, and the login is dropped. In the same page it waits, silently,
///   for the next try or for the form to go;
/// - a code, another secret or a new password is asked for: a step of the sign-in, which Dew waits out. A password sent
///   to that other form without a username is a second secret or another try, which nothing tells apart;
/// - nothing says: Dew asks nothing, and the key button offers it (`holdUnsureLogin`).
/// It's in memory only, and erased when it's settled, when another is sent, when its time is up (`unsureLoginLifetime`
/// from its last step), when the page closes, and when Dew stops being the password manager.
extension PasswordsController {
  struct WaitingLogin: Equatable {
    enum Step { case code, newPassword, otherSecret }
    enum Phase: Equatable {
      /// Its form still shows, or nothing was heard yet.
      case sent
      /// Its form shows again, or was emptied.
      case failed
      /// Its form went: Dew asks unless it comes back.
      case gone
      /// Another page is loading, or being looked at.
      case page(looking: Bool)
      case step(Step)
    }

    var frameHost: String
    var username: String
    var password: String
    var overPlainHTTP: Bool
    /// The document it was sent from, then the one with its next step.
    var token: String
    var isMainFrame: Bool
    var source: PasswordsPageMessage.Source
    var phase = Phase.sent
    /// The document that showed its form again, or emptied it: the login failed there.
    var failedIn: String?
    /// The document that asked for another password in its place: the sign-in's next step, or the same one asked again.
    var otherSecretIn: String?
    /// Sent to that other form alone: Dew never asks about it, and only the key button has it.
    var isUnclear = false
    /// On a new page, a sub-frame shows the same form.
    var cameBackInFrame = false
    /// When the person clicked a link that leaves the page.
    var linkClickedAt: Date?

    /// Whether `form` is the one it was sent from: its password box has the same name or id, or there's a username too.
    func isSameForm(_ form: PasswordsPageMessage.Form) -> Bool {
      guard let mine = source.form else { return true }
      guard mine.isFresh == form.isFresh else { return false }
      return form.hasUsername || (!mine.name.isEmpty && mine.name == form.name) || (!mine.id.isEmpty && mine.id == form.id)
    }
  }

  /// The login last asked about, for a form that comes back late (`comesBackWithin`).
  struct AskedLogin: Equatable {
    var login: WaitingLogin
    var pending: PendingSave
  }

  // The waits, in seconds.
  /// From a form going, or a page loading, to asking.
  private static let settles: TimeInterval = 1
  /// The same for a form gone at once, or a sub-frame's document, which a page often puts back.
  private static let settlesSlowly: TimeInterval = 3
  /// A form still there says nothing by then.
  private static let answersWithin: TimeInterval = 10
  /// A page that never finishes loading is looked at anyway.
  private static let loadsWithin: TimeInterval = 5
  private static let comesBackWithin: TimeInterval = 10

  // MARK: Sent

  /// `namesUser`: its form had the username, which an earlier step gave otherwise.
  func loginSent(_ new: WaitingLogin, how: PasswordsPageMessage.Sent, namesUser: Bool, tabID: UUID) {
    var new = new
    let old = waitingLogins[tabID]
    let goes = how == .left || how == .leaving
    if let old, how != .unsure, !namesUser, new.source.form?.isFresh != true,
       old.phase == .step(.otherSecret) || old.otherSecretIn == new.token,
       // Its form or page going is what follows one already sent.
       !(goes && old.isUnclear && old.failedIn != new.token) {
      if new.password != old.password, SiteMatching.samePasswordSite(old.frameHost, new.frameHost) {
        if !old.username.isEmpty { new.username = old.username }
        new.otherSecretIn = new.token
        new.isUnclear = true
        forgetWaitingLogin(tabID: tabID)
        forgetUnsureLogin(tabID: tabID)
        guard !new.username.isEmpty, let pending = save(of: new), !isDeclined(pending, tabID: tabID) else { return }
        wait(for: new, tabID: tabID)
        cantTell(tabID: tabID)
        return follow(new, how: how, tabID: tabID)
      }
      if how == .sent {
        var old = old
        old.token = new.token
        return wait(for: old, tabID: tabID)
      }
    }
    // The form or the page going is what follows a login already sent, unless that one failed: then it's the next try,
    // sent unseen.
    if goes, var old {
      guard old.failedIn == new.token, new.password != old.password, new.source.form.map(old.isSameForm) ?? true else { return }
      if old.phase != .failed {
        // Told after the page showed what came of it.
        old.password = new.password
        if !new.username.isEmpty { old.username = new.username }
        waitingLogins[tabID] = old
        if case .step = old.phase {
          forgetUnsureLogin(tabID: tabID)
          cantTell(tabID: tabID)
        }
        return
      }
    }
    if new.username.isEmpty, let old, SiteMatching.samePasswordSite(old.frameHost, new.frameHost) { new.username = old.username }
    // Against what Dew keeps, Apple Passwords' logins included only where a fill left a copy: asking the helper for a
    // password would ask the person for Touch ID.
    let pending = new.username.isEmpty ? nil : save(of: new)
    if how == .unsure { return holdUnsureLogin(tabID: tabID, frameHost: new.frameHost, pending) }
    forgetWaitingLogin(tabID: tabID)
    guard let pending, !isDeclined(pending, tabID: tabID) else { return }
    forgetUnsureLogin(tabID: tabID)
    wait(for: new, tabID: tabID)
    follow(new, how: how, tabID: tabID)
  }

  private func follow(_ new: WaitingLogin, how: PasswordsPageMessage.Sent, tabID: UUID) {
    switch how {
    case .left: formWent(tabID: tabID, asksIn: Self.settles)
    // Told after the next page had started: this one's.
    case .leaving where !isReported(token: new.token, tabID: tabID): pageStarted(tabID: tabID, byPerson: personLeft(token: new.token, tabID: tabID), failed: false)
    default: later(Self.answersWithin, tabID: tabID) { $0.cantTell(tabID: tabID) }
    }
  }

  private func save(of login: WaitingLogin) -> PendingSave? {
    var pending = pendingSave(frameHost: login.frameHost, username: login.username, password: login.password)
    pending?.overPlainHTTP = login.overPlainHTTP
    return pending
  }

  /// `login` waits from now, for `unsureLoginLifetime`.
  private func wait(for login: WaitingLogin, tabID: UUID) {
    waitingLogins[tabID] = login
    waitingExpiries[tabID]?.cancel()
    waitingExpiries[tabID] = Task { @MainActor [weak self, sleep] in
      await sleep(.seconds(Self.unsureLoginLifetime))
      guard !Task.isCancelled else { return }
      self?.forgetWaitingLogin(tabID: tabID)
    }
  }

  private func later(_ seconds: TimeInterval, tabID: UUID, _ then: @escaping @MainActor (PasswordsController) -> Void) {
    outcomeTimers[tabID]?.cancel()
    outcomeTimers[tabID] = Task { @MainActor [weak self, sleep] in
      await sleep(.seconds(seconds))
      guard !Task.isCancelled, let self else { return }
      then(self)
    }
  }

  func forgetWaitingLogin(tabID: UUID) {
    outcomeTimers.removeValue(forKey: tabID)?.cancel()
    waitingExpiries.removeValue(forKey: tabID)?.cancel()
    waitingLogins[tabID] = nil
    askedLogins[tabID] = nil
  }

  // MARK: What the page shows next

  func pageAsksFor(_ what: PasswordsPageMessage.After, token: String, isMainFrame: Bool, tabID: UUID) {
    guard let login = waitingLogins[tabID] else { return askedFormShown(what, token: token, tabID: tabID) }
    if case .page(let looking) = login.phase {
      if looking, isMainFrame, what != .link { pageShows(what, token: token, tabID: tabID) }
      return
    }
    guard login.token == token else { return }
    switch what {
    case .link:
      waitingLogins[tabID]?.linkClickedAt = now()
    case .none(let early):
      if case .step = login.phase { return formWent(tabID: tabID, asksIn: Self.settles) }
      guard early else { return formWent(tabID: tabID, asksIn: Self.settles) }
      // Gone at once: a sign-in, or a Cancel where the page has no form to tell them apart.
      login.source.own ? formWent(tabID: tabID, asksIn: Self.settlesSlowly) : cantTell(tabID: tabID)
    case let .login(form, isEmpty, same):
      if same, login.phase == .step(.otherSecret) { return }
      guard same || login.isSameForm(form) || login.source.changes else {
        // A sign-up gone, and a login there instead: it worked.
        return login.source.form?.isFresh == true ? formWent(tabID: tabID, asksIn: Self.settles) : stepStarted(.otherSecret, tabID: tabID)
      }
      if isEmpty, login.source.changes { return formWent(tabID: tabID, asksIn: Self.settles) }
      if isEmpty || login.phase != .sent { formCameBack(tabID: tabID) }
    case .fresh:
      login.source.form?.isFresh == true ? formCameBack(tabID: tabID) : stepStarted(.newPassword, tabID: tabID)
    case .code:
      stepStarted(.code, tabID: tabID)
    }
  }

  private func formWent(tabID: UUID, asksIn seconds: TimeInterval) {
    waitingLogins[tabID]?.phase = .gone
    later(seconds, tabID: tabID) { $0.ask(tabID: tabID) }
  }

  private func formCameBack(tabID: UUID) {
    guard var login = waitingLogins[tabID] else { return }
    outcomeTimers.removeValue(forKey: tabID)?.cancel()
    // On the key button since its form stayed or went at once: mistyped, as it turns out. After a code step it isn't.
    if login.phase == .sent || login.phase == .gone, unsureLogins[tabID]?.login.password == login.password { forgetUnsureLogin(tabID: tabID) }
    login.phase = .failed
    login.failedIn = login.token
    waitingLogins[tabID] = login
  }

  /// The key button has it meanwhile.
  private func stepStarted(_ step: WaitingLogin.Step, tabID: UUID) {
    guard var login = waitingLogins[tabID] else { return }
    outcomeTimers.removeValue(forKey: tabID)?.cancel()
    login.phase = .step(step)
    if step == .otherSecret { login.otherSecretIn = login.token }
    wait(for: login, tabID: tabID)
    holdUnsureLogin(tabID: tabID, frameHost: login.frameHost, save(of: login))
  }

  /// The key button has it. What the page does next can still settle it.
  private func cantTell(tabID: UUID) {
    guard let login = waitingLogins[tabID] else { return }
    holdUnsureLogin(tabID: tabID, frameHost: login.frameHost, save(of: login))
  }

  /// The key button alone has it.
  private func neverTold(tabID: UUID) {
    cantTell(tabID: tabID)
    forgetWaitingLogin(tabID: tabID)
  }

  private func failed(tabID: UUID) {
    forgetWaitingLogin(tabID: tabID)
    forgetUnsureLogin(tabID: tabID)
  }

  /// It worked. New or an update is worked out again: it may have been saved since.
  func ask(tabID: UUID) {
    guard let login = waitingLogins[tabID] else { return }
    if login.isUnclear { return neverTold(tabID: tabID) }
    forgetWaitingLogin(tabID: tabID)
    forgetUnsureLogin(tabID: tabID)
    guard let pending = save(of: login) else { return }
    askedLogins[tabID] = AskedLogin(login: login, pending: pending)
    later(Self.comesBackWithin, tabID: tabID) { $0.askedLogins[tabID] = nil }
    offerSave(tabID: tabID, pending)
  }

  /// Its form is back in the page after Dew asked: the prompt goes, and the login waits again.
  private func askedFormShown(_ what: PasswordsPageMessage.After, token: String, tabID: UUID) {
    guard let asked = askedLogins[tabID], asked.login.token == token, !asked.login.source.changes,
          case let .login(form, _, same) = what, same || asked.login.isSameForm(form) else { return }
    guard withdrawAsked(asked, tabID: tabID) else { return }
    var login = asked.login
    login.phase = .failed
    login.failedIn = login.token
    wait(for: login, tabID: tabID)
  }

  private func withdrawAsked(_ asked: AskedLogin, tabID: UUID) -> Bool {
    forgetWaitingLogin(tabID: tabID)
    return withdrawSave(tabID: tabID, asked.pending)
  }

  /// A document shows a login form (`fields`): on a new page, or in a sub-frame's new document, the login's own coming
  /// back.
  func formShown(_ form: PasswordsPageMessage.Form, token: String, frameHost: String, isMainFrame: Bool, tabID: UUID) {
    func comesBack(_ login: WaitingLogin) -> Bool {
      login.token != token && !login.source.changes && SiteMatching.samePasswordSite(login.frameHost, frameHost) && login.isSameForm(form)
    }
    if let login = waitingLogins[tabID] {
      guard !isMainFrame, comesBack(login) else { return }
      switch login.phase {
      case .page: waitingLogins[tabID]?.cameBackInFrame = true
      case .gone: failed(tabID: tabID)
      default: break
      }
    } else if let asked = askedLogins[tabID], comesBack(asked.login) {
      _ = withdrawAsked(asked, tabID: tabID)
    }
  }

  // MARK: Pages

  /// The document `token` went, with no new page in the tab yet: a new page starts right after, a sub-frame loads its
  /// own, or the page wrote itself again.
  func documentWent(token: String, tabID: UUID) {
    guard let login = waitingLogins[tabID], login.token == token, login.phase != .gone else { return }
    if case .page = login.phase { return }
    guard login.isMainFrame else { return formWent(tabID: tabID, asksIn: Self.settlesSlowly) }
    waitingLogins[tabID]?.phase = .page(looking: false)
    later(Self.settles, tabID: tabID) { $0.look(tabID: tabID) }
  }

  func pageStarted(tabID: UUID, byPerson: Bool, failed: Bool) {
    guard var login = waitingLogins[tabID] else { return }
    let clicked = login.linkClickedAt.map { now().timeIntervalSince($0) < Self.answersWithin } ?? false
    if byPerson || clicked || failed { return neverTold(tabID: tabID) }
    login.phase = .page(looking: false)
    login.cameBackInFrame = false
    waitingLogins[tabID] = login
    later(Self.loadsWithin, tabID: tabID) { $0.look(tabID: tabID) }
  }

  func pageLoaded(tabID: UUID) {
    guard waitingLogins[tabID]?.phase == .page(looking: false) else { return }
    later(Self.settles, tabID: tabID) { $0.look(tabID: tabID) }
  }

  /// The new engine loads the page from its address: nothing is settled before that page starts.
  func pageReplaced(tabID: UUID) {
    guard waitingLogins[tabID] != nil else { return }
    outcomeTimers.removeValue(forKey: tabID)?.cancel()
    waitingLogins[tabID]?.phase = .page(looking: false)
  }

  /// Asks the page's main frame what it shows, unless the sign-in ended on another site.
  private func look(tabID: UUID) {
    guard let login = waitingLogins[tabID], login.phase == .page(looking: false) else { return }
    guard let url = mainFrameURL(tabID), let origin = Self.originString(url), let host = SiteMatching.host(of: url),
          SiteMatching.samePasswordSite(host, login.frameHost) else {
      return pageShows(.none(early: false), token: login.token, tabID: tabID)
    }
    waitingLogins[tabID]?.phase = .page(looking: true)
    let payload = PasswordsPageScript.DispatchPayload.look(origin: origin)
    // No answer: the page has no login script, and so no field.
    later(Self.settles, tabID: tabID) { $0.pageShows(.none(early: false), token: login.token, tabID: tabID) }
    guard let evaluateInFrame else { return dispatch(tabID, payload) }
    let timer = outcomeTimers[tabID]
    Task { @MainActor [weak self] in
      let answer = await evaluateInFrame(tabID, payload)
      guard let self, answer == nil || answer == PasswordsPageScript.notDispatchedJSON, let timer, outcomeTimers[tabID] == timer,
            waitingLogins[tabID]?.phase == .page(looking: true) else { return }
      pageShows(.none(early: false), token: login.token, tabID: tabID)
    }
  }

  private func pageShows(_ what: PasswordsPageMessage.After, token: String, tabID: UUID) {
    guard let login = waitingLogins[tabID] else { return }
    outcomeTimers.removeValue(forKey: tabID)?.cancel()
    waitingLogins[tabID]?.token = token
    waitingLogins[tabID]?.isMainFrame = true
    if login.cameBackInFrame { return failed(tabID: tabID) }
    switch what {
    case .none, .link: ask(tabID: tabID)
    case .code: stepStarted(.code, tabID: tabID)
    // A change-password page shows its form again whether or not the change went through.
    case .login where login.source.changes, .fresh where login.source.changes: neverTold(tabID: tabID)
    case .login(let form, _, _) where login.isSameForm(form): failed(tabID: tabID)
    case .login: login.source.form?.isFresh == true ? ask(tabID: tabID) : stepStarted(.otherSecret, tabID: tabID)
    case .fresh: login.source.form?.isFresh == true ? failed(tabID: tabID) : stepStarted(.newPassword, tabID: tabID)
    }
  }

  // MARK: Pop-ups

  /// A pop-up goes: what its waiting login asks when it worked. Otherwise its key button has it, which goes to the page
  /// that opened it (`moveUnsureLogin`).
  func settleOnClose(tabID: UUID, closedItself: Bool) -> PendingSave? {
    guard let login = waitingLogins[tabID] else { return nil }
    guard !login.isUnclear, closedItself || login.phase == .gone else {
      neverTold(tabID: tabID)
      return nil
    }
    failed(tabID: tabID)
    return save(of: login).flatMap { isDeclined($0, tabID: tabID) ? nil : $0 }
  }

  /// The pop-up became a page of its own, its document as it was.
  func moveWaitingLogin(from tabID: UUID, to successor: UUID) {
    guard let login = waitingLogins[tabID] else { return }
    forgetWaitingLogin(tabID: tabID)
    wait(for: login, tabID: successor)
    switch login.phase {
    case .gone: formWent(tabID: successor, asksIn: Self.settles)
    case .page:
      waitingLogins[successor]?.phase = .page(looking: false)
      later(Self.settles, tabID: successor) { $0.look(tabID: successor) }
    case .sent: later(Self.answersWithin, tabID: successor) { $0.cantTell(tabID: successor) }
    case .failed, .step: break
    }
  }
}
