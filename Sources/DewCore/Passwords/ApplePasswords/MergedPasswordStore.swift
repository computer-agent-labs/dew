import Foundation

/// Dew Keychain with Apple Passwords in it, once the person connects it (`usesApple`): one list, Dew Keychain's logins
/// with the Passwords app's for the sites loaded so far, a login in both shown once.
///
/// - Fill: a login the Passwords app has fills from it (the helper hands the password over, asking for Touch ID where
///   it's on), and leaves a copy in Dew Keychain, or brings Dew's copy up to date. Any other fills from Dew Keychain.
/// - Save: a sign-in with a new login or a new password goes straight to the Passwords app, whose own panel is the only
///   ask (`saveThroughPanel`). Dew Keychain keeps a copy once the helper's list shows it went through; Not Now keeps
///   nothing anywhere. Only when the helper can't take it does Dew ask "Save password?" itself, and that save is Dew
///   Keychain's only (`saveFromDew`): sent to the Passwords app as well, its panel would ask a second time. Such a
///   login, also in the Passwords app with its older password, fills from Dew Keychain until the Passwords app's copy
///   changes (`ApplePasswordsLinks.isKeptInDewOnly`), so its next fill doesn't put the old password back.
/// - Deleted in Passwords: when a site's logins come back without one Dew copied from them, Dew keeps its copy, marked
///   (`isDeletedInPasswords`), and Dew Agent stops using it.
/// - Dew Agent uses Dew Keychain's logins alone (`agentMayUse`, `agentPassword`): never one only the Passwords app has,
///   or one marked deleted there, and never through the helper.
///
/// Editing, deleting, one-time codes and imports are Dew Keychain's.
public final class MergedPasswordStore: PasswordStore, @unchecked Sendable {
  public let keychain: any PasswordStore
  public let apple: ApplePasswordsStore
  public let links: ApplePasswordsLinks
  private let usesApple: @Sendable () -> Bool
  private let lock = NSLock()
  /// The logins only the Passwords app has, as `credentials()` last listed them.
  private var appleOnly: Set<String> = []
  /// How long the check after a save waits before it asks once more (the helper may answer before the write lands).
  public var recheckAfter: Duration = .seconds(1)
  public var sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }

  public init(keychain: any PasswordStore, apple: ApplePasswordsStore, links: ApplePasswordsLinks = ApplePasswordsLinks(),
              usesApple: @escaping @Sendable () -> Bool) {
    self.keychain = keychain
    self.apple = apple
    self.links = links
    self.usesApple = usesApple
    apple.onSiteAnswered = { [weak links] host, logins in links?.siteAnswered(host: host, logins: logins) }
  }

  // MARK: Listing

  public func credentials() throws -> [SavedCredential] {
    let own = try keychain.credentials()
    guard usesApple() else {
      lock.withLock { appleOnly = [] }
      return own
    }
    let ids = Set(own.map(\.id))
    let added = try apple.credentials().filter { !ids.contains($0.id) }
    lock.withLock { appleOnly = Set(added.map(\.id)) }
    return (own + added).sorted { ($0.host, $0.username) < ($1.host, $1.username) }
  }

  /// Dew Keychain has a copy, and the Passwords app still has it as far as Dew knows.
  public func agentMayUse(_ credential: SavedCredential) -> Bool {
    !lock.withLock { appleOnly.contains(credential.id) } && !links.isDeleted(credential.id)
  }

  public func isDeletedInPasswords(_ credential: SavedCredential) -> Bool { links.isDeleted(credential.id) }

  /// A fill of `credential` comes from the Passwords app: one it has, unless Dew's own save of it is newer.
  public func fillsFromApple(_ credential: SavedCredential) -> Bool {
    usesApple() && apple.has(credential) && !links.isKeptInDewOnly(credential.id)
  }

  /// The helper asks before it hands `credential`'s password over, so Dew asks nothing of its own for its fill or copy.
  public func sourceAsksToFill(_ credential: SavedCredential) -> Bool { fillsFromApple(credential) && apple.asksToFill }

  // MARK: Passwords

  /// The Passwords app's password when one was readied for this fill (`loadPassword`): Dew Keychain's copy is made or
  /// brought up to date with it. Else Dew Keychain's.
  public func password(host: String, username: String) throws -> String? {
    if fillsFromApple(SavedCredential(host: host, username: username)), let readied = try apple.password(host: host, username: username) {
      keepCopy(host: host, username: username, password: readied)
      return readied
    }
    return try keychain.password(host: host, username: username)
  }

  public func agentPassword(host: String, username: String) throws -> String? {
    guard !links.isDeleted(SavedCredential(host: host, username: username).id) else { return nil }
    return try keychain.password(host: host, username: username)
  }

  private func keepCopy(host: String, username: String, password: String) {
    let id = SavedCredential(host: host, username: username).id
    if (try? keychain.password(host: host, username: username)) != password {
      let label = (try? keychain.credentials())?.first { $0.id == id }?.label ?? ""
      guard (try? keychain.upsert(host: host, username: username, password: password, label: label)) != nil else { return }
    }
    lock.withLock { _ = appleOnly.remove(id) }
    links.copied(id)
  }

  public func loadPassword(host: String, username: String) async {
    guard fillsFromApple(SavedCredential(host: host, username: username)) else { return }
    await apple.loadPassword(host: host, username: username)
  }

  // MARK: By site

  public var answersBySite: Bool { usesApple() }
  public var needsConnecting: Bool { usesApple() && apple.needsConnecting }
  public var canSave: Bool { keychain.canSave }

  public func loadLogins(forHost host: String) async -> Bool {
    guard usesApple() else { return false }
    let marked = links.deleted
    let changed = await apple.loadLogins(forHost: host)
    return changed || links.deleted != marked
  }

  public var savesThroughPanel: Bool { usesApple() }

  /// A sign-in's login to the Passwords app, whose panel asks Save (or Update) or Not Now; the helper answers OK either
  /// way, so its list says which: the login new there, or its date moved. Dew Keychain keeps a copy only then. A site
  /// the person chose Never for gets nothing. Throws when the helper can't take it (not connected, or not answering).
  public func saveThroughPanel(host: String, username: String, password: String) async throws -> PanelSave {
    guard usesApple(), apple.canSave, let before = await apple.checkSite(forHost: host) else {
      throw ApplePasswordsClient.Failure.notPaired
    }
    guard !before.neverSaves else { return .neverForSite }
    // Its panel is up until the person answers. An error from here on (it stopped answering mid-panel) is a save that
    // may or may not have landed: the check says.
    _ = try? await apple.saveBySite(host: host, username: username, password: password)
    func wentThrough(_ after: ApplePasswordsStore.SiteCheck?) -> Bool {
      guard let after, let now = after.modified[username] else { return false }
      guard let was = before.modified[username] else { return true }
      // A login it had: the panel's Update moves its date. With no date, Dew can't tell, and keeps nothing.
      return now != nil && now != was
    }
    // Asked again once, a moment later: the helper may answer before the write lands.
    var landed = wentThrough(await apple.checkSite(forHost: host))
    if !landed {
      await sleep(recheckAfter)
      landed = wentThrough(await apple.checkSite(forHost: host))
    }
    guard landed else { return .notSaved }
    let id = SavedCredential(host: host, username: username).id
    let label = (try? keychain.credentials())?.first { $0.id == id }?.label ?? ""
    // In the Passwords app either way: a copy Dew couldn't write comes with its next fill.
    if (try? keychain.upsert(host: host, username: username, password: password, label: label)) != nil {
      links.copied(id)
    }
    return .saved
  }

  // MARK: Dew Keychain's

  /// A save in Dew itself (its own prompt, which shows only when the Passwords app couldn't take the login, or an edit in
  /// Settings) is Dew Keychain's alone: with the Passwords app connected, a new password is remembered as such.
  public func saveFromDew(host: String, username: String, password: String, label: String, overPlainHTTP: Bool) throws {
    let id = SavedCredential(host: SiteMatching.normalizedHost(host) ?? host, username: username).id
    let before = usesApple() ? try? keychain.password(host: SiteMatching.normalizedHost(host) ?? host, username: username) : nil
    try upsert(host: host, username: username, password: password, label: label, overPlainHTTP: overPlainHTTP)
    guard usesApple(), before != password else { return }
    links.keptInDewOnly(id)
  }

  public func save(host: String, username: String, password: String, label: String) throws {
    try keychain.save(host: host, username: username, password: password, label: label)
  }

  public func delete(host: String, username: String) throws {
    try keychain.delete(host: host, username: username)
    links.forget(SavedCredential(host: host, username: username).id)
  }

  public func oneTimeCode(host: String, username: String) throws -> OneTimeCodeSeed? {
    try keychain.oneTimeCode(host: host, username: username)
  }

  public func saveOneTimeCode(_ seed: OneTimeCodeSeed?, host: String, username: String) throws {
    try keychain.saveOneTimeCode(seed, host: host, username: username)
  }

  public func loginsWithOneTimeCodes() throws -> Set<String> { try keychain.loginsWithOneTimeCodes() }
}

/// Which of Dew Keychain's logins are copies from the Passwords app, and which of those it no longer has ("Deleted in
/// Passwords"), by `SavedCredential.id`. Kept in the profile's `passwords.json` (`onChange`).
public final class ApplePasswordsLinks: @unchecked Sendable {
  /// What's kept, as the profile saves it.
  public struct Kept: Equatable, Sendable {
    public var copied: Set<String> = []
    public var deleted: Set<String> = []
    /// Logins saved in Dew Keychain alone while the Passwords app had them, each with the date the Passwords app gave its
    /// copy since ("" until it answers with one): a later date there is a newer password, which fills from it again.
    public var keptInDewOnly: [String: String] = [:]

    public init(copied: Set<String> = [], deleted: Set<String> = [], keptInDewOnly: [String: String] = [:]) {
      self.copied = copied
      self.deleted = deleted.intersection(copied)
      self.keptInDewOnly = keptInDewOnly
    }
  }

  private let lock = NSLock()
  private var kept: Kept
  /// Called on any thread after a change, with all of it.
  public var onChange: (@Sendable (Kept) -> Void)?

  public init(_ kept: Kept = Kept()) {
    self.kept = kept
  }

  public var copied: Set<String> { lock.withLock { kept.copied } }
  public var deleted: Set<String> { lock.withLock { kept.deleted } }
  public func isDeleted(_ id: String) -> Bool { lock.withLock { kept.deleted.contains(id) } }
  /// Dew's own save of the login is newer than the Passwords app's copy: it fills from Dew Keychain.
  public func isKeptInDewOnly(_ id: String) -> Bool { lock.withLock { kept.keptInDewOnly[id] != nil } }

  /// Dew Keychain has a copy of the Passwords app's login now: it isn't deleted there, and it's the same password.
  func copied(_ id: String) {
    change { kept in
      let added = kept.copied.insert(id).inserted
      let current = kept.keptInDewOnly.removeValue(forKey: id) != nil
      return kept.deleted.remove(id) != nil || added || current
    }
  }

  /// Dew's own prompt saved the login in Dew Keychain alone. Saved again so, it's still the Passwords app's copy since
  /// the first time that tells.
  func keptInDewOnly(_ id: String) {
    change { kept in
      guard kept.keptInDewOnly[id] == nil else { return false }
      kept.keptInDewOnly[id] = ""
      return true
    }
  }

  /// Dew Keychain's copy is gone.
  func forget(_ id: String) {
    change { kept in
      let removed = kept.copied.remove(id) != nil
      let dewOnly = kept.keptInDewOnly.removeValue(forKey: id) != nil
      return kept.deleted.remove(id) != nil || removed || dewOnly
    }
  }

  /// A site's logins as the helper answered them: a copy of one no longer there is marked, one there again isn't. A
  /// login kept in Dew alone takes the Passwords app's date the first time it gives one, and fills from it again once
  /// that date moves (a newer password there).
  func siteAnswered(host: String, logins: [ApplePasswordsClient.Login]) {
    let dates = Dictionary(logins.map { (SavedCredential(host: host, username: $0.username).id, $0.modified) },
                           uniquingKeysWith: { a, _ in a })
    change { kept in
      var changed = false
      for id in kept.copied where id.hasPrefix(host + "\u{1}") {
        changed = (dates[id] != nil ? kept.deleted.remove(id) != nil : kept.deleted.insert(id).inserted) || changed
      }
      for (id, since) in kept.keptInDewOnly where id.hasPrefix(host + "\u{1}") {
        guard let date = dates[id] ?? nil, date != since else { continue }
        if since.isEmpty { kept.keptInDewOnly[id] = date } else { kept.keptInDewOnly[id] = nil }
        changed = true
      }
      return changed
    }
  }

  private func change(_ body: (inout Kept) -> Bool) {
    let after = lock.withLock { () -> Kept? in body(&kept) ? kept : nil }
    if let after { onChange?(after) }
  }
}
