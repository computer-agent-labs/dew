import Foundation
import Security

/// Apple Passwords, once the person connects it: logins come from the Passwords app through Apple's Passwords helper
/// (`ApplePasswordsClient`). Dew fills and saves through `MergedPasswordStore`, which keeps it beside Dew Keychain.
///
/// The helper answers by site, not with a full list, and over a pipe, so the controller asks ahead
/// (`loadLogins(forHost:)` as a login field shows, `loadPassword` before a fill) and the synchronous reads then answer
/// from what came back: `credentials()` the logins loaded so far, `password` the one readied for the fill, once.
/// Saving goes to the helper too (`saveBySite`). Nothing is kept on disk, the pairing included: the helper keeps it only
/// while it runs. With "Stay connected" on (`stayConnected`), a keeper holds the helper and the pairing past Dew's quit
/// (`ApplePasswordsKeeper`), so a Dew opened later goes on without a code; off, each launch of Dew pairs anew. Editing
/// and deleting stay in the Passwords app.
public final class ApplePasswordsStore: PasswordStore, @unchecked Sendable {
  /// Where Apple Passwords stands, for the key button and Settings.
  public enum State: Equatable, Sendable {
    /// Not paired with the helper that runs now: connect first.
    case notConnected
    case connected
    /// The helper quit, didn't answer, or answered in a way Dew can't read: Dew fills nothing until it answers again.
    case notAnswering
  }

  public var client: ApplePasswordsClient { lock.withLock { clientValue } }
  private var clientValue: ApplePasswordsClient
  /// What the client asks through: Dew's own helper (`ownTransport`), or a keeper's line.
  private var transport: any ApplePasswordsTransport
  /// The helper Dew starts itself, for pairing; a keeper's line replaces it while one holds the pairing.
  private var ownTransport: any ApplePasswordsTransport
  private let keeping: (any ApplePasswordsKeeping)?
  private let srpGroup: ApplePasswordsSRP.Group
  private var stays = true
  /// The pairing in use, for a hand-over at quit.
  private var session: ApplePasswordsSession?
  private let lock = NSLock()
  /// The logins loaded for each site, and when.
  private var sites: [String: (usernames: [String], at: Date)] = [:]
  /// A password readied for the fill about to happen (`loadPassword`), by `SavedCredential.id`.
  private var readied: [String: (password: String, at: Date)] = [:]
  private var stateValue: State
  /// How long a site's logins are used before the helper is asked again (they can change in the Passwords app).
  public var freshFor: TimeInterval = 60
  /// How long a readied password waits for its fill.
  public var readiedFor: TimeInterval = 30
  public var now: @Sendable () -> Date = Date.init
  /// Called on any thread when `state` changes.
  public var onStateChange: (@Sendable (State) -> Void)?
  /// Called on any thread with each site's logins as the helper answered them (all of them, no passwords).
  public var onSiteAnswered: (@Sendable (String, [ApplePasswordsClient.Login]) -> Void)?
  private var asksToFillValue = false

  /// `keeping`: how a pairing outlives Dew's quit (nil: it doesn't, as in a test run).
  public convenience init(transport: any ApplePasswordsTransport = ApplePasswordsProcessTransport(),
                          keeping: (any ApplePasswordsKeeping)? = nil) {
    self.init(transport: transport, keeping: keeping, srpGroup: .rfc5054_3072)
  }

  /// Tests swap in a smaller SRP group where the test checks the store or keeper rather than 3072-bit math.
  init(transport: any ApplePasswordsTransport = ApplePasswordsProcessTransport(),
       keeping: (any ApplePasswordsKeeping)? = nil, srpGroup: ApplePasswordsSRP.Group) {
    self.srpGroup = srpGroup
    self.clientValue = ApplePasswordsClient(transport: transport, srpGroup: srpGroup)
    self.transport = transport
    self.ownTransport = transport
    self.keeping = keeping
    self.stateValue = .notConnected
  }

  public var state: State { lock.withLock { stateValue } }

  /// "Stay connected after you quit Dew" (on by default). Off, a keeper already holding the pairing ends when Dew quits,
  /// and the pairing in use works until then.
  public var stayConnected: Bool {
    get { lock.withLock { stays } }
    set {
      let link = lock.withLock { () -> ApplePasswordsKeeperLink? in
        stays = newValue
        return transport as? ApplePasswordsKeeperLink
      }
      link?.setStay(newValue)
    }
  }

  /// Whether a pairing can outlive Dew's quit here (not in a test run).
  public var keepsPairings: Bool { keeping != nil }

  /// At launch, with Apple Passwords the choice: the pairing a keeper kept from Dew's last run, if there is one. True:
  /// connected with it, no code asked.
  @discardableResult
  public func attachToKeeper() async -> Bool {
    let (current, stay) = lock.withLock { (transport, stays) }
    guard state == .notConnected, let keeping, !(current is ApplePasswordsKeeperLink),
          let link = await Self.off({ keeping.attach(stay: stay) }) else { return false }
    use(link, session: link.session)
    return true
  }

  /// Quitting with "Stay connected" turned on after Dew paired: the pairing goes to a keeper now. Nothing is under way.
  public func handOverBeforeQuitting() {
    let (own, paired, stay) = lock.withLock { (transport is ApplePasswordsKeeperLink ? nil : transport, session, stays) }
    guard stay, let own, let paired, state == .connected, let keeping,
          let link = keeping.handOver(own, session: paired, stay: true) else { return }
    use(link, session: paired)
  }

  /// Another password manager chosen: the helper quits (it runs while Apple Passwords is the choice, and starts again on
  /// the next ask), and the pairing goes with it, a keeper's included.
  public func quitHelper() {
    endKeeper()
    (lock.withLock { transport } as? ApplePasswordsProcessTransport)?.stop()
    lock.withLock {
      clientValue = ApplePasswordsClient(transport: transport, srpGroup: srpGroup)
      session = nil
      sites = [:]
      readied = [:]
    }
    set(.notConnected)
  }

  /// E2E: a stand-in for Apple's helper, paired as `session` (nil: not paired). What was loaded goes.
  public func e2eUse(_ transport: any ApplePasswordsTransport, session: ApplePasswordsSession?) {
    quitHelper()
    lock.withLock {
      self.transport = transport
      ownTransport = transport
      clientValue = ApplePasswordsClient(transport: transport, session: session, srpGroup: srpGroup)
      self.session = session
      sites = [:]
      readied = [:]
    }
    set(session == nil ? .notConnected : .connected)
  }

  /// Pairing made: used from now on, for as long as the helper runs. With "Stay connected" on, a keeper takes the helper
  /// and the pairing first (Dew stays the helper's parent), and Dew asks through it.
  public func connected(_ session: ApplePasswordsSession) async {
    let (own, stay) = lock.withLock { (transport, stays) }
    if stay, let keeping, !(own is ApplePasswordsKeeperLink),
       let link = await Self.off({ keeping.handOver(own, session: session, stay: true) }) {
      return use(link, session: session)
    }
    // The client asks with this pairing from now on, wherever it was made (the client's own pairing, E2E's stand-in).
    lock.withLock {
      clientValue = ApplePasswordsClient(transport: transport, session: session, srpGroup: srpGroup)
      self.session = session
    }
    set(.connected)
  }

  /// Pairing dropped (the person disconnected, or the helper no longer knows it). A keeper holding it ends.
  public func disconnect() async {
    endKeeper()
    await client.forget()
    lock.withLock {
      session = nil
      sites = [:]
      readied = [:]
    }
    set(.notConnected)
  }

  /// A keeper's line in use: it ends (and the helper with it), and Dew's own helper is the one asked again.
  private func endKeeper() {
    let link = lock.withLock { () -> ApplePasswordsKeeperLink? in
      guard let link = transport as? ApplePasswordsKeeperLink else { return nil }
      transport = ownTransport
      clientValue = ApplePasswordsClient(transport: ownTransport, srpGroup: srpGroup)
      session = nil
      return link
    }
    link?.end()
  }

  private func use(_ link: ApplePasswordsKeeperLink, session: ApplePasswordsSession) {
    lock.withLock {
      transport = link
      clientValue = ApplePasswordsClient(transport: link, session: session, srpGroup: srpGroup)
      self.session = session
      sites = [:]
      readied = [:]
    }
    set(.connected)
  }

  /// Blocking work (a keeper's line) off Swift's own threads.
  private static func off<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { done in DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work()) } }
  }

  // MARK: PasswordStore

  public var answersBySite: Bool { true }
  public var needsConnecting: Bool { state == .notConnected }
  /// "Save password?" asks only while the helper answers: a save then would only fail.
  public var canSave: Bool { state == .connected }

  public func credentials() throws -> [SavedCredential] {
    lock.withLock {
      sites.flatMap { host, site in site.usernames.map { SavedCredential(host: host, username: $0) } }
    }.sorted { ($0.host, $0.username) < ($1.host, $1.username) }
  }

  public func password(host: String, username: String) throws -> String? {
    let id = SavedCredential(host: host, username: username).id
    return lock.withLock {
      defer { readied[id] = nil }
      guard let entry = readied[id], now().timeIntervalSince(entry.at) < readiedFor else { return nil }
      return entry.password
    }
  }

  public func save(host: String, username: String, password: String, label: String) throws {
    throw PasswordStoreError.keychain(errSecUnimplemented)
  }

  public func delete(host: String, username: String) throws {
    throw PasswordStoreError.keychain(errSecUnimplemented)
  }

  /// A new login, or a new password for one: the helper tells which, so no saved password is read first (that read
  /// would ask for Touch ID).
  public func saveBySite(host: String, username: String, password: String) async throws {
    guard state != .notConnected else { throw ApplePasswordsClient.Failure.notPaired }
    do {
      try await client.save(host: host, username: username, password: password)
      set(.connected)
      lock.withLock {
        var usernames = sites[host]?.usernames ?? []
        if !usernames.contains(username) { usernames.append(username) }
        sites[host] = (usernames, now())
        readied[SavedCredential(host: host, username: username).id] = nil
      }
    } catch {
      await failed(error)
      throw error
    }
  }

  public func loadLogins(forHost host: String) async -> Bool {
    let fresh = lock.withLock { sites[host].map { now().timeIntervalSince($0.at) < freshFor } ?? false }
    guard !fresh else { return false }
    return await askLogins(forHost: host)?.changed ?? false
  }

  /// `host` as the helper has it now: when each login last changed, and whether the person chose Never for it (the
  /// checks around a save through its panel); nil when it doesn't answer.
  public func checkSite(forHost host: String) async -> SiteCheck? {
    guard let answer = await askLogins(forHost: host)?.answer else { return nil }
    return SiteCheck(modified: Dictionary(answer.logins.map { ($0.username, $0.modified) }, uniquingKeysWith: { a, _ in a }),
                     neverSaves: answer.neverSaves)
  }

  /// A site's logins by username, each with when it last changed (nil: the helper didn't say).
  public struct SiteCheck: Equatable, Sendable {
    public var modified: [String: String?]
    public var neverSaves: Bool
  }

  private func askLogins(forHost host: String) async -> (answer: ApplePasswordsClient.SiteLogins, changed: Bool)? {
    guard state != .notConnected else { return nil }
    do {
      let answer = try await client.siteLogins(host: host)
      let usernames = answer.logins.map(\.username)
      set(.connected)
      let changed = lock.withLock {
        asksToFillValue = answer.asksToFill
        let changed = sites[host]?.usernames != usernames
        sites[host] = (usernames, now())
        return changed
      }
      onSiteAnswered?(host, answer.logins)
      return (answer, changed)
    } catch {
      await failed(error)
      return nil
    }
  }

  /// Whether `credential` is one of the helper's, as last loaded for its site (`credentials()`).
  public func has(_ credential: SavedCredential) -> Bool {
    lock.withLock { sites[credential.host]?.usernames.contains(credential.username) == true }
  }

  /// The helper asks before it hands over a password, as its last answer said (`ApplePasswordsClient.SiteLogins`): Dew
  /// asks nothing of its own for a fill from it then. False until it has answered.
  public var asksToFill: Bool { lock.withLock { asksToFillValue } }

  public func loadPassword(host: String, username: String) async {
    guard state != .notConnected else { return }
    do {
      guard let login = try await client.password(host: host, username: username), let password = login.password else { return }
      set(.connected)
      lock.withLock { readied[SavedCredential(host: host, username: username).id] = (password, now()) }
    } catch {
      await failed(error)
    }
  }

  private func failed(_ error: Error) async {
    if error as? ApplePasswordsClient.Failure == .notPaired {
      await disconnect()
    } else {
      set(.notAnswering)
    }
  }

  private func set(_ state: State) {
    let changed = lock.withLock { () -> Bool in
      defer { stateValue = state }
      return stateValue != state
    }
    if changed { onStateChange?(state) }
  }
}
