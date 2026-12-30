import Foundation

/// "Use a strong password" on a new-password box, for an app that keeps suggested passwords (`PasswordsController.kept`):
/// - it shows only on a box the person focused themselves, on a secure page's own site, not a private page, while Dew is
///   the password manager and can save (`newPasswordFocused`). Its list has no logins and nothing else;
/// - a pick first keeps the password in the Keychain (`KeptPassword`), then fills it (`fillStrongPassword`): one that
///   can't be kept never reaches the page. No Touch ID: it protects nothing yet;
/// - when the form is sent, a new login is saved without a prompt, since the pick was the yes, and the kept copy goes once
///   the login reads back. A saved login's new password still asks, and the one it replaces is kept
///   (`strongPasswordSent`, `keepReplaced`). With no username, a declined prompt or a password changed by hand, the copy
///   stays;
/// - the site's login lists offer kept passwords for 30 days (`keptPasswords(forPageHost:field:)`), filled after Touch ID
///   as a login is. The sign-in that goes through makes one a login.
extension PasswordsController {
  /// A new-password box in focus. Apart from `lastFocusedField`: a saved login never fills one.
  struct NewPasswordFocus: Equatable {
    var token: String
    var frameOrigin: String
    var fieldId: Int?
    var typedUsername: String
  }

  /// What a page's list offers: the same password each time it opens.
  struct StrongOffer {
    var token: String
    var rules: NewPasswordRules
    /// Nil: the rules allow nothing strong, so they aren't tried again.
    var password: String?
    /// "Use one without symbols".
    var plain: String?
    var triedPlain = false
  }

  /// A password the person picked in a tab, until the tab closes: a form sent with it is known by it.
  struct StrongPick {
    var password: String
    var kept: KeptPassword
    /// Its copy is gone: a login has it.
    var isSaved = false
    /// The login Dew saved with it, unasked, and when. For `retryWindow` the page's next try may correct that one without
    /// asking.
    var savedLogin: (id: String, at: Date)?
  }

  /// How long a pick counts as the site's last try: "Use one without symbols" shows again on its next page.
  static let retryWindow: TimeInterval = 600
  /// The work a page's document gets out of Dew making passwords. The page writes the rules, can change them, and can ask
  /// again on its own.
  static let strongPasswordTime: TimeInterval = 0.1

  // MARK: The list

  func newPasswordFocused(tabID: UUID, token: String, frameOrigin: String, isMainFrame: Bool, pageHost: String, frameHost: String,
                          rect: CGRect, devicePixelRatio: Double, typedUsername: String, seq: Int?, fieldId: Int?,
                          box: PasswordsPageMessage.NewPassword) {
    let last = newPasswordFocus[tabID]
    if last?.token != token || last?.frameOrigin != frameOrigin || last?.fieldId != fieldId { focusGeneration[tabID, default: 0] += 1 }
    newPasswordFocus[tabID] = NewPasswordFocus(token: token, frameOrigin: frameOrigin, fieldId: fieldId, typedUsername: typedUsername)
    let byPerson = personFocused(tabID: tabID, token: token, frameOrigin: frameOrigin, field: .newPassword, fieldId: fieldId)
    guard byPerson, offersStrongPasswords(tabID: tabID, frameOrigin: frameOrigin), opensLists(tabID),
          let passwords = strongPasswords(tabID: tabID, token: token, frameHost: frameHost, box: box) else {
      return hide(tabID: tabID)
    }
    var suggestion = Suggestion(
      token: token, frameOrigin: frameOrigin, isMainFrame: isMainFrame, pageHost: pageHost, field: .newPassword, rect: rect,
      devicePixelRatio: devicePixelRatio, frameOffset: nil, credentials: [], showsImportRow: false,
      // A box that has its password: ⏎ sends the form, as it would with the list closed.
      selectedIndex: box.filled ? -1 : 0, visible: true, seq: seq)
    suggestion.byPerson = true
    suggestion.strongPasswords = passwords
    showList(suggestion, tabID: tabID)
  }

  private func offersStrongPasswords(tabID: UUID, frameOrigin: String) -> Bool {
    isActive && kept != nil && store.canSave && isSecure(tabID: tabID, frameOrigin: frameOrigin) && !isPrivatePage(tabID)
  }

  private func isSecure(tabID: UUID, frameOrigin: String) -> Bool {
    Self.isSecureForAgent(mainFrameURL(tabID)) && Self.isSecureForAgent(URL(string: frameOrigin))
  }

  /// The password to offer, then one without symbols once this one was picked: the site may have refused it. Nil when the
  /// box's rules allow nothing strong.
  private func strongPasswords(tabID: UUID, token: String, frameHost: String, box: PasswordsPageMessage.NewPassword) -> [String]? {
    let last = strongPicks[tabID]?.last { $0.kept.kind == .suggested && SiteMatching.samePasswordSite($0.kept.host, frameHost) }
    func make(symbols: Bool = true) -> String? {
      let left = Self.strongPasswordTime - strongPasswordWork[tabID, default: 0]
      guard left > 0 else { return nil }
      let start = SuggestedPassword.workDone()
      defer { strongPasswordWork[tabID, default: 0] += SuggestedPassword.workDone() - start }
      return SuggestedPassword.make(for: box.rules, symbols: symbols, limit: left)
    }
    var offer: StrongOffer
    if let current = strongOffers[tabID], current.token == token, current.rules == box.rules {
      offer = current
    } else {
      offer = StrongOffer(token: token, rules: box.rules, password: make())
      strongOffers[tabID] = offer
    }
    guard var password = offer.password else { return nil }
    // The list reads out what the box holds.
    if box.filled, let last, last.password != password, last.password != offer.plain { password = last.password }
    offer.password = password
    let retries = box.filled || last.map { now().timeIntervalSince($0.kept.date) < Self.retryWindow } == true
    if retries, !offer.triedPlain, !password.allSatisfy({ $0.isLetter || $0.isNumber }) {
      offer.triedPlain = true
      offer.plain = make(symbols: false)
    }
    strongOffers[tabID] = offer
    return [password] + (retries ? offer.plain.map { [$0] } ?? [] : [])
  }

  // MARK: The pick

  /// ⏎ on the highlighted row, from a key the app saw the person press. The page's word for one isn't enough: an agent's
  /// key looks the same to it, and the pick asks for no Touch ID. True when a row was taken.
  public func returnPicksStrongPassword(tabID: UUID) -> Bool {
    guard let suggestion = suggestions[tabID], suggestion.visible, suggestion.isNewPassword, suggestion.selectedIndex >= 0 else { return false }
    selectRow(tabID: tabID, index: suggestion.selectedIndex)
    return true
  }

  /// Keeps `password` (one the tab's list offers), then fills it into the box it was offered on. Throws `.notKept` with
  /// nothing filled when it can't be kept.
  public func fillStrongPassword(tabID: UUID, password: String) async throws {
    guard let kept, let focus = newPasswordFocus[tabID], let fieldId = focus.fieldId, let offer = strongOffers[tabID],
          offer.token == focus.token, password == offer.password || password == offer.plain,
          offersStrongPasswords(tabID: tabID, frameOrigin: focus.frameOrigin),
          let pageURL = mainFrameURL(tabID), let pageOrigin = Self.originString(pageURL),
          let frameHost = SiteMatching.host(of: URL(string: focus.frameOrigin)), let pageHost = SiteMatching.host(of: pageURL),
          SiteMatching.samePasswordSite(pageHost, frameHost) else { throw FillError.noLoginField }
    // Picked again with its copy still there: that one stands.
    var added: KeptPassword?
    if strongPicks[tabID]?.contains(where: { $0.password == password && !$0.isSaved }) != true {
      let username = focus.typedUsername.isEmpty ? recentUsername(tabID: tabID, frameHost: frameHost) ?? "" : focus.typedUsername
      let item = KeptPassword(host: frameHost, username: username, date: now(), kind: .suggested)
      do { try kept.keep(password, as: item) } catch { throw FillError.notKept }
      cachedKept = nil
      added = item
      // Before the page has it: a form a page sends at once is known by it.
      notePick(StrongPick(password: password, kept: item), tabID: tabID)
    }
    let payload = PasswordsPageScript.DispatchPayload.fillPassword(origin: focus.frameOrigin, pageOrigin: pageOrigin, token: focus.token,
                                                                   password: password, expectedFieldId: fieldId)
    guard let evaluateInFrame else { return dispatch(tabID, payload) }
    guard let answer = await evaluateInFrame(tabID, payload) else {
      // No answer: the page may have it, so the copy stays.
      throw FillError.noLoginField
    }
    guard Self.didFillLogin(answer) else {
      if let added {
        strongPicks[tabID]?.removeAll { $0.kept.id == added.id }
        forget(added.id)
      }
      throw FillError.noLoginField
    }
  }

  private func notePick(_ pick: StrongPick, tabID: UUID) {
    strongPicks[tabID, default: []].removeAll { $0.kept.id == pick.kept.id }
    strongPicks[tabID, default: []].append(pick)
    if strongPicks[tabID]!.count > 20 { strongPicks[tabID]!.removeFirst() }
  }

  // MARK: The form is sent

  /// The tab's pick a form was sent with: one Dew made, or a kept one filled again.
  func strongPick(tabID: UUID, frameHost: String, password: String) -> StrongPick? {
    strongPicks[tabID]?.last { $0.password == password && SiteMatching.samePasswordSite($0.kept.host, frameHost) }
  }

  /// A form sent with a password the person picked. False: not one, or a login of theirs it would replace, which the
  /// save prompt asks about.
  func strongPasswordSent(tabID: UUID, frameHost: String, username: String, password: String, overPlainHTTP: Bool) -> Bool {
    guard let pick = strongPick(tabID: tabID, frameHost: frameHost, password: password), !isPrivatePage(tabID) else { return false }
    // Nothing is guessed: the kept copy stands.
    guard !username.isEmpty else { return true }
    guard var pending = pendingSave(frameHost: frameHost, username: username, password: password) else {
      // Saved already, or the store won't say (its copy goes only once a login reads back).
      settle(pick, tabID: tabID, host: frameHost, username: username)
      return true
    }
    pending.overPlainHTTP = overPlainHTTP
    let login = SavedCredential(host: pending.host, username: username).id
    let ownLogin = strongPicks[tabID]?.contains {
      $0.savedLogin.map { $0.id == login && now().timeIntervalSince($0.at) < Self.retryWindow } == true
    } == true
    guard !store.savesThroughPanel, !pending.isUpdate || ownLogin else {
      nameKept(pick, username: username, tabID: tabID)
      return false
    }
    do {
      if pending.isUpdate { _ = try keepReplaced(host: pending.host, username: username, by: password) }
      try savePrompted(host: pending.host, username: username, password: password, overPlainHTTP: overPlainHTTP)
    } catch {
      nameKept(pick, username: username, tabID: tabID)
      return false
    }
    storeDidChange()
    if let at = strongPicks[tabID]?.firstIndex(where: { $0.kept.id == pick.kept.id }) { strongPicks[tabID]?[at].savedLogin = (login, now()) }
    settle(pick, tabID: tabID, host: pending.host, username: username)
    onSavedStrongPassword(tabID)
    return true
  }

  /// `pick`'s copy goes once a login of the site has the password, read back from the store.
  func settle(_ pick: StrongPick, tabID: UUID, host: String, username: String) {
    let key = Self.usernameKey(username)
    let logins = [SavedCredential(host: host, username: username)]
      + credentials(forPageHost: host).filter { Self.usernameKey($0.username) == key }
    guard logins.contains(where: { (try? store.password(host: $0.host, username: $0.username)) == pick.password }) else { return }
    forget(pick.kept.id)
    if let at = strongPicks[tabID]?.firstIndex(where: { $0.kept.id == pick.kept.id }) { strongPicks[tabID]?[at].isSaved = true }
    // The next new-password box on this page is another password's.
    strongOffers[tabID] = nil
  }

  /// A picked password is about to replace a saved login's: that one is kept first. Throws when it can't be, and then
  /// nothing is replaced. Returns the kept one.
  func keepReplaced(host: String, username: String, by password: String) throws -> KeptPassword? {
    guard let kept, let old = try store.password(host: host, username: username), old != password else { return nil }
    let item = KeptPassword(host: host, username: username, date: now(), kind: .previous)
    try kept.keep(old, as: item)
    cachedKept = nil
    return item
  }

  /// The username the form was sent with goes on a copy that stays, so a username field can offer it too.
  private func nameKept(_ pick: StrongPick, username: String, tabID: UUID) {
    guard let kept, !pick.isSaved, pick.kept.username != username else { return }
    var named = pick.kept
    named.id = UUID()
    named.username = username
    guard (try? kept.keep(pick.password, as: named)) != nil else { return }
    forget(pick.kept.id)
    if let at = strongPicks[tabID]?.firstIndex(where: { $0.kept.id == pick.kept.id }) { strongPicks[tabID]?[at].kept = named }
  }

  // MARK: Getting one back

  /// The site's kept passwords, newest first. A username field offers only those whose username is known.
  func keptPasswords(tabID: UUID, frameOrigin: String, frameHost: String, field: PasswordsPageMessage.Field) -> [KeptPassword] {
    guard kept != nil, field == .username || field == .password, isSecure(tabID: tabID, frameOrigin: frameOrigin) else { return [] }
    return allKeptPasswords()
      .filter { SiteMatching.samePasswordSite($0.host, frameHost) && (field == .password || !$0.username.isEmpty) }
      .sorted { $0.date > $1.date }
  }

  /// Every kept password still in its 30 days. Older ones are deleted as they're read.
  private func allKeptPasswords() -> [KeptPassword] {
    guard let kept else { return [] }
    if let cachedKept { return cachedKept.filter { now().timeIntervalSince($0.date) < KeptPassword.lifetime } }
    let all = (try? kept.keptPasswords()) ?? []
    let expired = all.filter { now().timeIntervalSince($0.date) >= KeptPassword.lifetime }
    for item in expired { try? kept.forgetKept(item.id) }
    let live = all.filter { item in !expired.contains { $0.id == item.id } }
    cachedKept = live
    return live
  }

  /// Fills a kept password into the field it was picked on, after the app authenticated the person: `fillAndConfirm`'s
  /// checks.
  public func fillKeptAndConfirm(tabID: UUID, kept item: KeptPassword, target expected: FillTarget) async throws {
    let payload = try prepareFillPayload(tabID: tabID, credential: item.credential, target: expected, kept: item)
    if let password = payload.password { notePick(StrongPick(password: password, kept: item), tabID: tabID) }
    guard let evaluateInFrame else { return dispatch(tabID, payload) }
    guard let answer = await evaluateInFrame(tabID, payload), Self.didFillLogin(answer) else { throw FillError.noLoginField }
  }

  /// The person deletes a login: the passwords it had before go too, or the site would still offer them. One Dew suggested
  /// that never became a login stays its 30 days: it may be the only copy of what the site has.
  public func deleteLogin(_ login: SavedCredential) throws {
    try store.delete(host: login.host, username: login.username)
    for item in allKeptPasswords() where item.kind == .previous && item.credential.id == login.id { forget(item.id) }
    storeDidChange()
  }

  private func forget(_ id: UUID) {
    try? kept?.forgetKept(id)
    cachedKept = nil
  }
}
