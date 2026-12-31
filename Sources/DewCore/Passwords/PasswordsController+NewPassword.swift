import Foundation

/// "Use a strong password" on a new-password box, for an app that keeps suggested passwords (`PasswordsController.kept`):
/// - it shows only on a box the person focused themselves, on a secure page's own site, not a private page, while Dew is
///   the password manager and can save (`newPasswordFocused`). Its list has no logins and nothing else;
/// - its row unfolds Length and Symbols (`StrongControls`), only for the person's own clicks. A pick remembers
///   what they set, but not on a site whose rules had moved it: one site's limit isn't every site's;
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
    /// The site may have refused one: it offers `plain` too.
    var retries = false
    /// What of the remembered choice the site's rules left as it was.
    var fits: Set<StrongControls.Control> = []
    /// What the person changed with the controls, and the password there was when they opened them (Esc puts it back).
    var changed: Set<StrongControls.Control> = []
    var before: (password: String, plain: String?, triedPlain: Bool, changed: Set<StrongControls.Control>)?
  }

  /// Length and Symbols as they stand, and what the site's rules leave to choose.
  public struct StrongControls: Equatable, Sendable {
    enum Control { case length, symbols }
    public var length: Int
    public var symbols: Bool
    public var lengths: ClosedRange<Int>
    public var symbolsRule: SuggestedPassword.SymbolsRule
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
  /// The work the person's own changes get, all of a document's and each one's: only a page's slow `pattern` needs it.
  static let strongChangesTime: TimeInterval = 1, strongChangeTime: TimeInterval = 0.05

  // MARK: The list

  func newPasswordFocused(tabID: UUID, token: String, frameOrigin: String, isMainFrame: Bool, pageHost: String, frameHost: String,
                          rect: CGRect, devicePixelRatio: Double, typedUsername: String, seq: Int?, fieldId: Int?,
                          box: PasswordsPageMessage.NewPassword) {
    let last = newPasswordFocus[tabID], shown = suggestions[tabID].flatMap { $0.visible && $0.isNewPassword ? $0 : nil }
    let sameBox = last?.token == token && last?.frameOrigin == frameOrigin && last?.fieldId == fieldId
    if !sameBox { focusGeneration[tabID, default: 0] += 1 }
    newPasswordFocus[tabID] = NewPasswordFocus(token: token, frameOrigin: frameOrigin, fieldId: fieldId, typedUsername: typedUsername)
    let byPerson = personFocused(tabID: tabID, token: token, frameOrigin: frameOrigin, field: .newPassword, fieldId: fieldId)
    guard byPerson, offersStrongPasswords(tabID: tabID, frameOrigin: frameOrigin), opensLists(tabID),
          let passwords = strongPasswords(tabID: tabID, token: token, frameHost: frameHost, box: box, isShown: shown != nil) else {
      return hide(tabID: tabID)
    }
    var suggestion = Suggestion(
      token: token, frameOrigin: frameOrigin, isMainFrame: isMainFrame, pageHost: pageHost, field: .newPassword, rect: rect,
      devicePixelRatio: devicePixelRatio, frameOffset: nil, credentials: [], showsImportRow: false,
      // A box that has its password: ⏎ sends the form, as it would with the list closed.
      selectedIndex: box.filled ? -1 : 0, visible: true, seq: seq)
    suggestion.byPerson = true
    suggestion.strongPasswords = passwords
    // The same box told again (the page scrolled): what's unfolded stays.
    if sameBox, shown?.controls != nil, let offer = strongOffers[tabID] { unfold(&suggestion, offer, tabID: tabID) }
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
  private func strongPasswords(tabID: UUID, token: String, frameHost: String, box: PasswordsPageMessage.NewPassword, isShown: Bool) -> [String]? {
    let last = strongPicks[tabID]?.last { $0.kept.kind == .suggested && SiteMatching.samePasswordSite($0.kept.host, frameHost) }
    var offer: StrongOffer
    if let current = strongOffers[tabID], current.token == token, current.rules == box.rules {
      offer = current
    } else {
      offer = StrongOffer(token: token, rules: box.rules, password: firstPassword(tabID: tabID, rules: box.rules))
      if let password = offer.password {
        let choice = strongPasswordChoice()
        if password.count == choice.length { offer.fits.insert(.length) }
        if SuggestedPassword.hasSymbols(password) == choice.symbols { offer.fits.insert(.symbols) }
      }
      strongOffers[tabID] = offer
    }
    guard let password = offer.password else { return nil }
    // The list reads out what the box holds, but not over what the person is changing in it.
    if box.filled, let last, last.password != password, last.password != offer.plain, !isShown || offer.changed.isEmpty {
      offer.password = last.password
      offer.changed = []
    }
    offer.retries = box.filled || last.map { now().timeIntervalSince($0.kept.date) < Self.retryWindow } == true
    strongOffers[tabID] = offer
    return offeredRows(tabID: tabID)
  }

  /// The password a box is first offered: to the remembered choice as near as its rules let it be, else the default.
  private func firstPassword(tabID: UUID, rules: NewPasswordRules) -> String? {
    let choice = strongPasswordChoice(), rule = SuggestedPassword.symbolsRule(for: rules)
    if choice != .standard {
      for symbols in rule == .free ? [choice.symbols, !choice.symbols] : [rule == .needed] {
        guard let lengths = SuggestedPassword.lengths(for: rules, symbols: symbols) else { continue }
        let length = min(max(choice.length, lengths.lowerBound), lengths.upperBound)
        if let password = makeStrong(tabID: tabID, rules: rules, length: length, symbols: symbols, exact: true) { return password }
      }
    }
    return makeStrong(tabID: tabID, rules: rules)
  }

  /// `byPerson`: for the person's own change, out of its work and not the page's.
  private func makeStrong(tabID: UUID, rules: NewPasswordRules, length: Int = SuggestedPassword.length, symbols: Bool = true,
                          exact: Bool = false, byPerson: Bool = false) -> String? {
    let left = byPerson ? min(Self.strongChangeTime, Self.strongChangesTime - strongChangesWork[tabID, default: 0])
      : Self.strongPasswordTime - strongPasswordWork[tabID, default: 0]
    guard left > 0 else { return nil }
    let start = SuggestedPassword.workDone()
    defer {
      let work = SuggestedPassword.workDone() - start
      if byPerson { strongChangesWork[tabID, default: 0] += work } else { strongPasswordWork[tabID, default: 0] += work }
    }
    return SuggestedPassword.make(for: rules, length: length, symbols: symbols, exact: exact, limit: left)
  }

  /// `offer`'s "Use one without symbols", as long as its password.
  private func makePlain(tabID: UUID, _ offer: StrongOffer, _ password: String) -> String? {
    makeStrong(tabID: tabID, rules: offer.rules, length: max(password.count, SuggestedPassword.minimumLength), symbols: false,
               byPerson: !offer.changed.isEmpty)
  }

  /// The rows of the tab's offer: its password, then one as long without symbols where the site may have refused it.
  private func offeredRows(tabID: UUID) -> [String] {
    guard var offer = strongOffers[tabID], let password = offer.password else { return [] }
    guard offer.retries, SuggestedPassword.hasSymbols(password) else { return [password] }
    if !offer.triedPlain {
      offer.triedPlain = true
      offer.plain = makePlain(tabID: tabID, offer, password)
      strongOffers[tabID] = offer
    }
    return [password] + (offer.plain.map { [$0] } ?? [])
  }

  // MARK: Length and Symbols

  /// "Use one without symbols" stays while the controls are over the password's row: under it, by the box, it holds that
  /// row's place. Under the row, the controls take its place.
  private func plainWhileOpen(tabID: UUID, _ offer: StrongOffer) -> String? {
    strongControlsAbove[tabID] == true && offer.retries ? offer.plain : nil
  }

  private func unfold(_ suggestion: inout Suggestion, _ offer: StrongOffer, tabID: UUID) {
    guard let password = offer.password else { return }
    let symbols = SuggestedPassword.hasSymbols(password), count = password.count
    let lengths = SuggestedPassword.lengths(for: offer.rules, symbols: symbols) ?? count...count
    suggestion.controls = StrongControls(length: count, symbols: symbols, lengths: min(lengths.lowerBound, count)...max(lengths.upperBound, count),
                                         symbolsRule: SuggestedPassword.symbolsRule(for: offer.rules))
    suggestion.strongPasswords = [password] + (plainWhileOpen(tabID: tabID, offer).map { [$0] } ?? [])
    suggestion.selectedIndex = 0
  }

  /// The row's button: unfolds the controls, or folds them and keeps the password they made.
  public func toggleStrongControls(tabID: UUID) {
    guard let suggestion = suggestions[tabID], suggestion.visible, suggestion.isNewPassword else { return }
    if suggestion.controls != nil { return fold(tabID: tabID) }
    guard var offer = strongOffers[tabID], let password = offer.password else { return }
    // One the list left out, under a password with no symbols, doesn't come back as the controls open: the row would move.
    if suggestion.rowCount == 1, offer.plain != nil { (offer.plain, offer.triedPlain) = (nil, false) }
    offer.before = (password, offer.plain, offer.triedPlain, offer.changed)
    strongOffers[tabID] = offer
    showControls(tabID: tabID)
  }

  private func fold(tabID: UUID) {
    let rows = offeredRows(tabID: tabID)
    guard var suggestion = suggestions[tabID] else { return }
    suggestion.controls = nil
    suggestion.strongPasswords = rows
    // Back on the row with the button, from the one under it.
    suggestions[tabID]?.selectedIndex = 0
    showList(suggestion, tabID: tabID)
  }

  private func showControls(tabID: UUID) {
    guard var suggestion = suggestions[tabID], let offer = strongOffers[tabID] else { return }
    unfold(&suggestion, offer, tabID: tabID)
    guard suggestion != suggestions[tabID] else { return }
    suggestions[tabID] = suggestion
    sendListState(tabID)
  }

  /// The person sets a length, or turns symbols on or off: a new password in the row. False, and the last one stays, when
  /// the site's rules turn that down.
  @discardableResult
  public func setStrongPassword(tabID: UUID, length: Int? = nil, symbols: Bool? = nil) -> Bool {
    guard let controls = suggestions[tabID]?.controls, var offer = strongOffers[tabID] else { return false }
    let wantsSymbols = symbols ?? controls.symbols
    guard wantsSymbols == controls.symbols || controls.symbolsRule == .free,
          let lengths = SuggestedPassword.lengths(for: offer.rules, symbols: wantsSymbols) else { return false }
    let wantsLength = min(max(length ?? controls.length, lengths.lowerBound), lengths.upperBound)
    guard wantsLength != controls.length || wantsSymbols != controls.symbols else { return false }
    guard let password = makeStrong(tabID: tabID, rules: offer.rules, length: wantsLength, symbols: wantsSymbols, exact: true, byPerson: true) else { return false }
    offer.password = password
    offer.changed.insert(length == nil ? .symbols : .length)
    // One on screen changes with it, or stays as it was: the row never goes from under the person.
    let plain = plainWhileOpen(tabID: tabID, offer)
    offer.plain = plain.map { makePlain(tabID: tabID, offer, password) ?? $0 }
    offer.triedPlain = plain != nil
    strongOffers[tabID] = offer
    showControls(tabID: tabID)
    return true
  }

  /// Esc the app saw the person press while Length and Symbols are open: folds them, with the password there was. False when
  /// they're folded: the page's Esc, which closes the list.
  public func escapeStrongControls(tabID: UUID) -> Bool {
    guard let suggestion = suggestions[tabID], suggestion.visible, suggestion.controls != nil else { return false }
    if var offer = strongOffers[tabID], let before = offer.before, before.password != offer.password {
      (offer.password, offer.plain, offer.triedPlain, offer.changed) = before
      strongOffers[tabID] = offer
    }
    fold(tabID: tabID)
    return true
  }

  /// The page has a password the person shaped: the next site starts from it. Not from what this site's rules had moved.
  private func rememberChoice(_ offer: StrongOffer, _ password: String) {
    guard password == offer.password else { return }
    var choice = strongPasswordChoice()
    let kept = choice
    if offer.changed.contains(.length), offer.fits.contains(.length) { choice.length = password.count }
    if offer.changed.contains(.symbols), offer.fits.contains(.symbols) { choice.symbols = SuggestedPassword.hasSymbols(password) }
    if choice != kept { rememberStrongPassword(choice) }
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
    guard let evaluateInFrame else {
      dispatch(tabID, payload)
      return rememberChoice(offer, password)
    }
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
    rememberChoice(offer, password)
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
