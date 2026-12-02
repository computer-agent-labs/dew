import CoreGraphics
import Foundation
import Observation

/// Engine-agnostic core of the built-in password manager ("Dew Keychain"): turns the content
/// script's messages into per-tab state (login fields found, the suggestions list next to a focused field, a pending
/// "Save password?"), and fills through `PasswordsPageScript.dispatchScript`.
///
/// Security rules (bodies are untrusted, `origin` / `isMainFrame` come from the engine):
/// - nothing happens unless Dew is the default password manager (`isActive`);
/// - logins are saved for the host of the frame that submitted them, or an update for the host of the saved login it
///   updates (never a host named by the page), and only asked about while the store can save (`PasswordStore.canSave`:
///   an account owns the open data) and none of the site's saved logins already has them (`pendingSave`);
/// - suggestions / fills only for http(s) frames of the same site as the tab's main frame, with logins of that site;
///   a fill targets the exact frame origin and token that reported the field, and needs a user action (click / ⏎ on a
///   suggestion, or the credentials modal), after the app's authentication (Touch ID / password);
/// - a one-time-code field lists the site's logins that have a one-time code, and a pick fills the login's current code
///   (worked out at that moment from its seed, `OneTimeCodeSeed`) the same way, by the same checks.
@MainActor
@Observable
public final class PasswordsController {
  public struct Suggestion: Equatable, Sendable {
    public var token: String
    public var frameOrigin: String
    public var isMainFrame: Bool
    public var pageHost: String
    public var field: PasswordsPageMessage.Field
    /// Field rect in CSS px of its frame's viewport.
    public var rect: CGRect
    public var devicePixelRatio: Double
    /// Sub-frame position in the page (CSS px), from the top frame; `.zero` for the main frame.
    public var frameOffset: CGPoint?
    public var credentials: [SavedCredential]
    public var showsImportRow: Bool
    /// Highlighted row (credentials, then "More Passwords", then the import row); old default 0.
    public var selectedIndex: Int
    public var visible: Bool

    /// A one-time-code field: its rows are the logins with a code, and nothing else.
    public var isCode: Bool { field == .code }

    /// Rows: credentials + "More Passwords" (+ "From Safari, Chrome…"); a code field's, its credentials alone.
    public var rowCount: Int { isCode ? credentials.count : credentials.count + 1 + (showsImportRow ? 1 : 0) }

    /// Field rect in the page's CSS px (frame offset applied); nil while a sub-frame's offset is unknown.
    public var pageRect: CGRect? {
      if isMainFrame { return rect }
      guard let frameOffset else { return nil }
      return rect.offsetBy(dx: frameOffset.x, dy: frameOffset.y)
    }
  }

  public struct PendingSave: Equatable, Sendable {
    public var host: String
    public var username: String
    public var password: String
    /// A login for (host, username) exists with another password.
    public var isUpdate: Bool
  }

  public enum RowAction: Equatable, Sendable {
    case fill(SavedCredential)
    /// A pick on a one-time-code field's list: the login's code, not its password.
    case fillCode(SavedCredential)
    case moreCredentials(host: String, typedUsername: String)
    case importPasswords
  }

  // MARK: State

  public private(set) var suggestions: [UUID: Suggestion] = [:]
  public private(set) var pendingSaves: [UUID: PendingSave] = [:]
  /// The page the save prompt was shown for, and the login it shows (`promptDidShow`). A later login on that page
  /// replaces its pending save (a page's own form after its frame's), but the prompt still shows the first one.
  private var promptedSave: (tabID: UUID, host: String, username: String)?
  public private(set) var tabsWithLoginFields: Set<UUID> = []
  /// Tabs where Dew Agent hands a sign-in to the person, or signs in, while another password manager is the default
  /// (`watchForAgent`): the login script runs there only to notice the person's own sign-in and to take Dew Agent's fill,
  /// never to suggest, prompt or fill on its own.
  /// Each watched tab's host when it was watched: the watch ends when the tab's page goes to another site (`tabDidNavigate`), and re-arms on
  /// the same site's next page (`PasswordsSystem.tabDidNavigate`), as a two-step sign-in moves between pages.
  @ObservationIgnored private var agentSites: [UUID: (host: String, since: Date)] = [:]
  /// The watched tabs, while their watch lasts (`agentWatchLifetime`).
  public var agentTabs: Set<UUID> { Set(agentSites.filter { now().timeIntervalSince($0.value.since) <= agentWatchLifetime }.keys) }
  /// How long a watch lasts: it ends sooner when Dew Agent's offer is answered or its sign-in finishes (`endAgentWatch`).
  @ObservationIgnored public var agentWatchLifetime: TimeInterval = 10 * 60
  /// The login the person signed in with on an agent tab, for Dew Agent's "Let Dew Agent use this login next time?"
  /// (`takeNoticedLogin`): gone once taken, or when the watch ends or runs out.
  @ObservationIgnored private var noticedLogins: [UUID: PendingSave] = [:]
  /// The login form each tab reported (`fields`), same site as its page, the main frame's first: what a pick from the
  /// title-bar key button's list fills when no field was focused yet.
  @ObservationIgnored private var reportedForms: [UUID: (token: String, frameOrigin: String, isMainFrame: Bool)] = [:]
  /// Bumped whenever saved logins change (views reload lists).
  public private(set) var revision = 0
  public var isActive: Bool
  /// Until true, suggestions offer "From Safari, Chrome…".
  public var importedPasswords: Bool

  @ObservationIgnored public let store: any PasswordStore
  @ObservationIgnored private var offsets: [String: CGPoint] = [:]
  @ObservationIgnored private var recentUsernames: [UUID: (host: String, username: String, date: Date)] = [:]
  @ObservationIgnored private var hideTasks: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored private var cachedCredentials: [SavedCredential]?
  /// The logins with a one-time code (`SavedCredential.id`), cached like the list.
  @ObservationIgnored private var cachedCodeLogins: Set<String>?
  /// When the store last refused to list logins (`allCredentials`).
  @ObservationIgnored private var failedReadAt: Date?
  /// Logins the user declined to save in a tab ("Not now"): not offered again until the tab closes.
  @ObservationIgnored private var declined: [UUID: Set<String>] = [:]

  // MARK: Hooks (app)

  /// Evaluate JS in a tab's main frame.
  @ObservationIgnored public var runScript: (UUID, String) -> Void = { _, _ in }
  /// The same, waiting for its JSON-encoded answer (nil: none, or the page couldn't run it): Dew Agent's sign-in.
  @ObservationIgnored public var evaluate: (UUID, String) async -> String? = { _, _ in nil }
  /// Current main-frame URL of a tab.
  @ObservationIgnored public var mainFrameURL: (UUID) -> URL? = { _ in nil }
  /// A row was chosen (click / ⏎): the app authenticates, then calls `fill(tabID:credential:)` — or opens the
  /// credentials modal / the import view.
  @ObservationIgnored public var onRowAction: (UUID, RowAction) -> Void = { _, _ in }
  /// A save / update prompt is pending for a tab.
  @ObservationIgnored public var onPendingSave: (UUID, PendingSave) -> Void = { _, _ in }
  /// Delay before a blur hides the list (lets a click on the popover land first).
  @ObservationIgnored public var blurDelay: Duration = .milliseconds(250)
  @ObservationIgnored public var now: () -> Date = Date.init
  /// How long a refused read lists nothing before the store is asked again. A locked login keychain may ask to be
  /// unlocked on each read, and logins are read on every login-field focus and Settings redraw.
  @ObservationIgnored public var retryAfterFailedRead: TimeInterval = 60
  /// Waits out the last moments of a one-time code before filling one for Dew Agent (tests make it instant).
  @ObservationIgnored public var sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) }

  public init(store: any PasswordStore, isActive: Bool = true, importedPasswords: Bool = false) {
    self.store = store
    self.isActive = isActive
    self.importedPasswords = importedPasswords
  }

  // MARK: Saved logins

  /// Every saved login (no secrets), cached until `storeDidChange()`. A read the store refused (a locked keychain, a
  /// denied prompt) lists nothing, and the store is asked again after `storeDidChange()` (Settings › Passwords calls
  /// it when unlocked) or `retryAfterFailedRead`, not on every call: before, the empty list was kept until a save.
  public func allCredentials() -> [SavedCredential] {
    if let cachedCredentials { return cachedCredentials }
    if let failedReadAt, now().timeIntervalSince(failedReadAt) < retryAfterFailedRead { return [] }
    do {
      let all = try store.credentials()
      cachedCredentials = all
      failedReadAt = nil
      return all
    } catch {
      failedReadAt = now()
      return []
    }
  }

  public func credentials(forPageHost host: String, typedUsername: String = "") -> [SavedCredential] {
    SiteMatching.credentials(allCredentials(), forPageHost: host, typedUsername: typedUsername)
  }

  /// The logins that have a one-time code (`SavedCredential.id`s): none when the store won't say.
  public func loginsWithOneTimeCodes() -> Set<String> {
    if let cachedCodeLogins { return cachedCodeLogins }
    let ids = (try? store.loginsWithOneTimeCodes()) ?? []
    cachedCodeLogins = ids
    return ids
  }

  /// Whether `credential` has a one-time code.
  public func hasOneTimeCode(_ credential: SavedCredential) -> Bool { loginsWithOneTimeCodes().contains(credential.id) }

  /// Call after any change to the store made elsewhere (manager, import).
  public func storeDidChange() {
    cachedCredentials = nil
    cachedCodeLogins = nil
    failedReadAt = nil
    revision += 1
  }

  // MARK: Messages

  /// Handles a `didReceiveScriptMessage`; returns false for other message names.
  @discardableResult
  public func handle(name: String, body: String, origin: URL?, isMainFrame: Bool, tabID: UUID) -> Bool {
    guard name == PasswordsPageScript.messageName else { return false }
    guard isActive || agentTabs.contains(tabID), let message = PasswordsPageMessage.decode(body), let origin, let frameHost = SiteMatching.host(of: origin),
          let frameOrigin = Self.originString(origin) else { return true }
    // Another password manager is the default: only what Dew Agent needs (the form, and the person's own sign-in), no list,
    // no keys, no "Save password?".
    if !isActive {
      switch message {
      case .fields, .username: break
      case let .submit(_, rawUsername, password):
        var username = rawUsername
        if username.isEmpty, let recent = recentUsernames[tabID], SiteMatching.samePasswordSite(recent.host, frameHost),
           now().timeIntervalSince(recent.date) < 600 {
          username = recent.username
        }
        if !username.isEmpty, let pageHost = SiteMatching.host(of: mainFrameURL(tabID)), SiteMatching.samePasswordSite(pageHost, frameHost) {
          let existing = try? store.password(host: frameHost, username: username)
          noticedLogins[tabID] = PendingSave(host: frameHost, username: username, password: password, isUpdate: existing != nil)
        }
        return true
      default: return true
      }
    }
    switch message {
    case let .fields(token, _):
      tabsWithLoginFields.insert(tabID)
      if let pageHost = SiteMatching.host(of: mainFrameURL(tabID)), SiteMatching.samePasswordSite(pageHost, frameHost),
         !(reportedForms[tabID]?.isMainFrame == true && !isMainFrame) {
        reportedForms[tabID] = (token, frameOrigin, isMainFrame)
      }

    case let .focus(token, field, rect, dpr, empty, typed):
      guard empty else { hide(tabID: tabID, token: token); return true }
      guard let pageHost = SiteMatching.host(of: mainFrameURL(tabID)), SiteMatching.samePasswordSite(pageHost, frameHost) else { return true }
      cancelHide(tabID)
      let isCode = field == .code
      // The list opens only with something to offer: the site's logins (a code field: those with a one-time code). With
      // none, nothing, as in Chrome and Safari; the title-bar key button still opens every login and Import.
      let credentials = isCode ? credentials(forPageHost: frameHost).filter(hasOneTimeCode) : credentials(forPageHost: frameHost, typedUsername: typed)
      guard !credentials.isEmpty else {
        hide(tabID: tabID, token: token)
        return true
      }
      let previous = suggestions[tabID]
      let suggestion = Suggestion(
        token: token, frameOrigin: frameOrigin, isMainFrame: isMainFrame, pageHost: pageHost, field: field, rect: rect,
        devicePixelRatio: dpr, frameOffset: isMainFrame ? .zero : offsets[token], credentials: credentials,
        showsImportRow: !importedPasswords && !isCode, selectedIndex: previous?.token == token && previous?.visible == true ? previous!.selectedIndex : 0,
        visible: true)
      suggestions[tabID] = suggestion
      tabsWithLoginFields.insert(tabID)
      sendListState(tabID)

    case let .hide(token):
      hide(tabID: tabID, token: token)

    case let .blur(token):
      guard suggestions[tabID]?.token == token else { return true }
      cancelHide(tabID)
      let delay = blurDelay
      hideTasks[tabID] = Task { @MainActor [weak self] in
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else { return }
        self?.hide(tabID: tabID, token: token)
      }

    case let .key(token, key):
      guard var suggestion = suggestions[tabID], suggestion.token == token, suggestion.visible else { return true }
      switch key {
      case .up:
        suggestion.selectedIndex = max(-1, suggestion.selectedIndex - 1)
      case .down:
        suggestion.selectedIndex = (suggestion.selectedIndex + 1) % suggestion.rowCount
      case .escape:
        hide(tabID: tabID, token: token)
        return true
      case .enter:
        selectRow(tabID: tabID, index: suggestion.selectedIndex)
        return true
      }
      suggestions[tabID] = suggestion
      sendListState(tabID)

    case let .offset(token, x, y):
      // Only the main frame knows where its sub-frames are.
      guard isMainFrame else { return true }
      offsets[token] = CGPoint(x: x, y: y)
      if offsets.count > 32 { offsets.removeAll() ; offsets[token] = CGPoint(x: x, y: y) }
      if var suggestion = suggestions[tabID], suggestion.token == token, !suggestion.isMainFrame {
        suggestion.frameOffset = CGPoint(x: x, y: y)
        suggestions[tabID] = suggestion
      }

    case let .username(_, username):
      recentUsernames[tabID] = (frameHost, username, now())

    case let .submit(_, rawUsername, password):
      // Signed out, a save would only fail ("Sign in to save passwords"): no prompt.
      guard store.canSave else { return true }
      var username = rawUsername
      if username.isEmpty, let recent = recentUsernames[tabID], SiteMatching.samePasswordSite(recent.host, frameHost),
         now().timeIntervalSince(recent.date) < 600 {
        username = recent.username
      }
      guard !username.isEmpty, let pending = pendingSave(frameHost: frameHost, username: username, password: password),
            declined[tabID]?.contains(SavedCredential(host: pending.host, username: pending.username).id) != true,
            pendingSaves[tabID] != pending else { return true }
      pendingSaves[tabID] = pending
      onPendingSave(tabID, pending)
    }
    return true
  }

  /// What a login sent from `frameHost` asks, or nil when nothing (also when the store won't say: a refused read, where
  /// a save would likely fail too).
  /// - The frame's host's own login with this username decides when there is one: it's the one Dew lists first and fills
  ///   there. The same password asks nothing; another offers to update it, whatever the site's other hosts hold (a stale
  ///   copy there would otherwise keep being filled).
  /// - Otherwise the site's logins decide, the ones Dew suggests and fills there (`credentials(forPageHost:)`, any host
  ///   of the site), so a login saved for `example.com` and sent from `login.example.com` is already saved: nil when one
  ///   has this username (case and surrounding spaces aside) and this password; a changed password updates the one with
  ///   this exact username, under its host; else it's a new login, saved for the frame's host.
  private func pendingSave(frameHost: String, username: String, password: String) -> PendingSave? {
    func saved(_ credential: SavedCredential) throws -> String? {
      try store.password(host: credential.host, username: credential.username)
    }
    do {
      if let own = try saved(SavedCredential(host: frameHost, username: username)) {
        return own == password ? nil : PendingSave(host: frameHost, username: username, password: password, isUpdate: true)
      }
      let key = Self.usernameKey(username)
      var update: SavedCredential?
      for credential in credentials(forPageHost: frameHost) where credential.host != frameHost || credential.username != username {
        guard Self.usernameKey(credential.username) == key, let saved = try saved(credential) else { continue }
        if saved == password { return nil }
        if update == nil, credential.username == username { update = credential }
      }
      if let update { return PendingSave(host: update.host, username: username, password: password, isUpdate: true) }
      return PendingSave(host: frameHost, username: username, password: password, isUpdate: false)
    } catch {
      return nil
    }
  }

  // MARK: Suggestions

  /// Click on a row, or ⏎ on the highlighted one.
  public func selectRow(tabID: UUID, index: Int) {
    guard let suggestion = suggestions[tabID], suggestion.visible else { return }
    let action: RowAction
    if let credential = suggestion.credentials[safe: index] {
      // Which fill a pick is travels with it: a list hidden since doesn't turn a later fill into a code fill.
      action = suggestion.isCode ? .fillCode(credential) : .fill(credential)
    } else if suggestion.isCode {
      return
    } else if index == suggestion.credentials.count {
      action = .moreCredentials(host: suggestion.pageHost, typedUsername: "")
    } else if suggestion.showsImportRow, index == suggestion.credentials.count + 1 {
      action = .importPasswords
    } else {
      return
    }
    hide(tabID: tabID, token: suggestion.token)
    onRowAction(tabID, action)
  }

  public func highlight(tabID: UUID, index: Int) {
    guard var suggestion = suggestions[tabID], suggestion.selectedIndex != index else { return }
    suggestion.selectedIndex = index
    suggestions[tabID] = suggestion
    sendListState(tabID)
  }

  /// The pointer is over the popover: keep it through the field's blur.
  public func cancelHide(_ tabID: UUID) {
    hideTasks.removeValue(forKey: tabID)?.cancel()
  }

  public func hide(tabID: UUID, token: String? = nil) {
    cancelHide(tabID)
    guard var suggestion = suggestions[tabID], token == nil || suggestion.token == token, suggestion.visible else { return }
    suggestion.visible = false
    suggestions[tabID] = suggestion
    sendListState(tabID)
  }

  private func sendListState(_ tabID: UUID) {
    guard let suggestion = suggestions[tabID] else { return }
    let payload = PasswordsPageScript.DispatchPayload.list(origin: suggestion.frameOrigin, token: suggestion.token, showing: suggestion.visible,
                                                           highlighted: suggestion.visible && suggestion.selectedIndex >= 0)
    runScript(tabID, PasswordsPageScript.dispatchScript(payload))
  }

  // MARK: Fill

  public enum FillError: Error, Equatable, Sendable {
    case noLoginField, notSameSite, missingPassword, missingCode
  }

  /// Where a fill for the tab goes: the field it last reported focused, else the login form it reported.
  private func fillTarget(_ tabID: UUID) -> (token: String, frameOrigin: String)? {
    if let suggestion = suggestions[tabID] { return (suggestion.token, suggestion.frameOrigin) }
    return reportedForms[tabID].map { ($0.token, $0.frameOrigin) }
  }

  /// Fills `credential` into the field the tab last reported (after the app authenticated the user), or, with no field
  /// focused yet (a pick from the title-bar key button's list), into the login form the page reported.
  public func fill(tabID: UUID, credential: SavedCredential) throws {
    guard let target = fillTarget(tabID) else { throw FillError.noLoginField }
    guard let pageURL = mainFrameURL(tabID), let pageOrigin = Self.originString(pageURL), let pageHost = SiteMatching.host(of: pageURL),
          let frameHost = SiteMatching.host(of: URL(string: target.frameOrigin)),
          SiteMatching.samePasswordSite(pageHost, frameHost),
          SiteMatching.samePasswordSite(credential.host, frameHost) else { throw FillError.notSameSite }
    guard let password = try? store.password(host: credential.host, username: credential.username) else { throw FillError.missingPassword }
    runScript(tabID, PasswordsPageScript.dispatchScript(.fill(origin: target.frameOrigin, pageOrigin: pageOrigin, token: target.token,
                                                              username: credential.username, password: password)))
  }

  /// Fills the login's current one-time code (worked out now from its seed) into the code field the person picked it on
  /// (a `.fillCode` row, after the app authenticated the user), by the same frame, token and site checks as `fill`.
  public func fillCode(tabID: UUID, credential: SavedCredential) throws {
    guard let suggestion = suggestions[tabID], suggestion.isCode else { throw FillError.noLoginField }
    guard let pageURL = mainFrameURL(tabID), let pageOrigin = Self.originString(pageURL), let pageHost = SiteMatching.host(of: pageURL),
          let frameHost = SiteMatching.host(of: URL(string: suggestion.frameOrigin)),
          SiteMatching.samePasswordSite(pageHost, frameHost),
          SiteMatching.samePasswordSite(credential.host, frameHost) else { throw FillError.notSameSite }
    guard let seed = try? store.oneTimeCode(host: credential.host, username: credential.username) else { throw FillError.missingCode }
    runScript(tabID, PasswordsPageScript.dispatchScript(.fillCode(origin: suggestion.frameOrigin, pageOrigin: pageOrigin, token: suggestion.token,
                                                                  code: seed.code(at: now()))))
  }

  /// What Dew Agent's sign-in came to (`agentFill`).
  public enum AgentFillOutcome: Equatable, Sendable {
    /// Filled: the password too, or only a first step's username; and sent, or not (no form, or its button does more
    /// than sign in: `AgentFill.button`). A code box in the form itself took the login's code too (`AgentFill.codeFilled`),
    /// or was left for the person (`AgentFill.codeKind`, and the form wasn't sent).
    case filled(password: Bool, submitted: Bool)
    /// A code step: Dew filled the login's current one-time code, and sent it or not.
    case code(submitted: Bool)
    /// A code step Dew can't fill: the page wants a texted or emailed code, or the login has no one-time code.
    case codeWanted(OneTimeCodeKind)
    /// A sign-in's code step Dew can't send itself (no form, no button, or one it doesn't take for a sign-in's: boxes
    /// that send themselves, a script's own button): nothing filled, so no code is left on the page.
    case codeCantSend
    /// A username or password form while the Allow covers only the code step: another sign-in, which asks again.
    case needsAllow
    /// A sign-in form inside a frame of the page took it; what it did there can't come back (the page after shows it).
    case sentToFrame
    case noLoginField
    /// The form does more than sign in (a sign-up, an email change, a new password): nothing filled.
    case notLogin
    /// Not a secure page, or the form, the page and the login aren't one site.
    case otherSite
    /// The store wouldn't give the password (a locked Keychain, a refused prompt).
    case unavailable
  }

  public struct AgentFill: Equatable, Sendable {
    public var outcome: AgentFillOutcome
    /// The password read for it, to take out of what Dew Agent reads afterwards; nil when none was read.
    public var password: String?
    /// The form's submit button, as it reads, when Dew left it unpressed because it does more than sign in.
    public var button: String?
    /// The one-time code worked out for it, to take out of what Dew Agent reads too; nil when the login has none.
    public var code: String?
    /// A code box in the sign-in form took the code (`.filled`).
    public var codeFilled = false
    /// What the page's code box wants, when Dew left it (`.filled`) or couldn't fill it (`.codeWanted` carries it too).
    public var codeKind: OneTimeCodeKind?
    /// The code may be on the page: filled, given to a frame (whose answer can't come back), or sent to a page that
    /// didn't answer. What Dew Agent reads is scrubbed of it then.
    public var codeReachedPage = false
    /// What to take out of what Dew Agent reads from now on: the password read for it, and the code when it may be on the page
    /// (a code the page script was sent but didn't fill isn't).
    public var secrets: [String] { (password.map { [$0] } ?? []) + (codeReachedPage ? code.map { [$0] } ?? [] : []) }
    /// A code box in the sign-in form that Dew left (`.filled`): what it wants.
    public var codeLeft: OneTimeCodeKind? { if case .filled = outcome, !codeFilled { codeKind } else { nil } }
    public init(_ outcome: AgentFillOutcome, password: String? = nil, button: String? = nil, code: String? = nil, codeFilled: Bool = false,
                codeKind: OneTimeCodeKind? = nil) {
      self.outcome = outcome; self.password = password; self.button = button
      self.code = code; self.codeFilled = codeFilled; self.codeKind = codeKind
    }
  }

  /// A page Dew Agent may sign in on: https, or a page on this Mac (localhost, 127.x, ::1), which browsers count as secure.
  nonisolated public static func isSecureForAgent(_ url: URL?) -> Bool {
    guard let url, let scheme = url.scheme?.lowercased() else { return false }
    if scheme == "https" { return true }
    guard scheme == "http", let host = url.host?.lowercased() else { return false }
    return host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "[::1]" || host.hasPrefix("127.")
  }

  /// Dew Agent's sign-in (`DewAgentSignIn.swift`; the person allowed it in the chat and proved it's them first): the person's
  /// fill's rules (the page, the form's frame and the login one site by the Public Suffix List, the exact frame and
  /// token that reported the form) plus a secure page and frame; then the form is sent. With no form reported yet (a
  /// first step with only a username), the top frame's own form, found by the page script. Works while Dew is the
  /// default password manager only.
  ///
  /// The login's one-time code, when it has one, goes along for a code step (or a code box in the form): worked out now,
  /// a code with under 3 seconds left waited out first. `password` false: the Allow covers only the code step (the
  /// password went in), so no username or password is sent, and a sign-in form comes back `needsAllow`.
  public func agentFill(tabID: UUID, credential: SavedCredential, password includePassword: Bool = true) async -> AgentFill {
    guard isActive || agentTabs.contains(tabID) else { return AgentFill(.unavailable) }
    guard let pageURL = mainFrameURL(tabID), Self.isSecureForAgent(pageURL), let pageOrigin = Self.originString(pageURL),
          let pageHost = SiteMatching.host(of: pageURL), SiteMatching.samePasswordSite(credential.host, pageHost) else { return AgentFill(.otherSite) }
    var target = (token: "", frameOrigin: pageOrigin)
    if let reported = fillTarget(tabID) {
      guard let frameURL = URL(string: reported.frameOrigin), Self.isSecureForAgent(frameURL), let frameHost = SiteMatching.host(of: frameURL),
            SiteMatching.samePasswordSite(pageHost, frameHost) else { return AgentFill(.otherSite) }
      target = reported
    }
    var password: String?
    if includePassword {
      guard let read = try? store.password(host: credential.host, username: credential.username) else { return AgentFill(.unavailable) }
      password = read
    }
    var code: String?
    if let seed = try? store.oneTimeCode(host: credential.host, username: credential.username) {
      let left = seed.secondsLeft(at: now())
      if left < 3 { await sleep(.seconds(left)) }
      code = seed.code(at: now())
    }
    let script = PasswordsPageScript.dispatchScript(.agentFill(origin: target.frameOrigin, pageOrigin: pageOrigin, token: target.token,
                                                               username: includePassword ? credential.username : nil, password: password, code: code))
    guard let answer = await evaluate(tabID, script) else {
      var unanswered = AgentFill(.noLoginField, password: password, code: code)
      unanswered.codeReachedPage = code != nil
      return unanswered
    }
    var filled = Self.agentFillOutcome(answer)
    filled.password = password
    filled.code = code
    filled.codeReachedPage = code != nil && (filled.codeFilled || filled.outcome == .sentToFrame)
    return filled
  }

  /// The page script's answer to an agent fill (JSON): what it filled and sent, the button it left unpressed, and a code
  /// box it filled or left; "relayed" when a sub-frame took it, whose answer can't come back. No secrets in it.
  nonisolated static func agentFillOutcome(_ answer: String) -> AgentFill {
    guard let data = answer.data(using: .utf8), let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
      return AgentFill(.noLoginField)
    }
    if value as? String == "relayed" { return AgentFill(.sentToFrame) }
    guard let filled = value as? [String: Any] else { return AgentFill(.noLoginField) }
    if filled["notLogin"] as? Bool == true { return AgentFill(.notLogin) }
    if filled["needsAllow"] as? Bool == true { return AgentFill(.needsAllow) }
    if filled["cantSend"] as? Bool == true { return AgentFill(.codeCantSend) }
    let submitted = filled["submitted"] as? Bool ?? false
    let button = (filled["button"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
    let kind = (filled["codeKind"] as? String).map { OneTimeCodeKind(page: $0) }
    if filled["code"] as? Bool == true, filled["user"] == nil, filled["pass"] == nil {
      return AgentFill(.code(submitted: submitted), button: submitted ? nil : button, codeFilled: true, codeKind: kind)
    }
    let user = filled["user"] as? Bool ?? false, pass = filled["pass"] as? Bool ?? false
    guard user || pass else {
      if let kind { return AgentFill(.codeWanted(kind), codeKind: kind) }
      return AgentFill(.noLoginField)
    }
    return AgentFill(.filled(password: pass, submitted: submitted), button: submitted ? nil : button, codeFilled: filled["code"] as? Bool == true,
                     codeKind: kind)
  }

  /// Another password manager is the default: the tab takes the login script's messages Dew Agent needs (`agentTabs`). The
  /// app evaluates the script there first.
  public func watchForAgent(_ tabID: UUID) {
    guard let host = SiteMatching.host(of: mainFrameURL(tabID)) else { return }
    agentSites[tabID] = (host, now())
  }

  /// The watch is done: Dew Agent's offer was answered, or its sign-in on the tab finished. What it noticed goes too.
  public func endAgentWatch(_ tabID: UUID) {
    agentSites[tabID] = nil
    noticedLogins[tabID] = nil
  }

  /// The login the person signed in with on an agent tab since it was watched, when it isn't the one saved already:
  /// once, and only while the watch lasts.
  public func takeNoticedLogin(tabID: UUID) -> PendingSave? {
    guard let noticed = noticedLogins.removeValue(forKey: tabID), agentTabs.contains(tabID) else { return nil }
    let saved = try? store.password(host: noticed.host, username: noticed.username)
    return saved == noticed.password ? nil : noticed
  }

  // MARK: Save prompt

  /// "Save" / "Update" in the prompt (username / password may have been edited there).
  public func confirmSave(tabID: UUID, username: String, password: String) throws {
    guard let pending = pendingSaves[tabID] else { return }
    try savePrompted(host: pending.host, username: username, password: password)
    pendingSaves[tabID] = nil
    storeDidChange()
  }

  /// Saves a login from a save prompt: a login already saved for (host, username) keeps its label, and no other login
  /// is touched (a username edited in the prompt is a new login; the one the page submitted under may be saved too).
  /// Call `storeDidChange()` after.
  public func savePrompted(host: String, username: String, password: String) throws {
    let label = allCredentials().first { $0.host == host && $0.username == username }?.label ?? ""
    try store.upsert(host: host, username: username, password: password, label: label)
  }

  /// "Not now" / Cancel: forget the prompt and don't offer this login again in the tab.
  public func dismissSave(tabID: UUID) {
    if let pending = pendingSaves[tabID] {
      declined[tabID, default: []].insert(SavedCredential(host: pending.host, username: pending.username).id)
    }
    pendingSaves[tabID] = nil
  }

  // MARK: Tab lifecycle

  /// Main-frame navigation committed: fields and suggestions belong to the old document (pending saves stay). A watch for
  /// Dew Agent ends when the page goes to another site, the login it noticed with it.
  public func tabDidNavigate(_ tabID: UUID) {
    if let watched = agentSites[tabID] {
      // The same site as passwords count it (the iOS app's site matching has the same rule).
      let sameSite = SiteMatching.host(of: mainFrameURL(tabID)).map { SiteMatching.samePasswordSite($0, watched.host) } ?? false
      if !sameSite {
        agentSites[tabID] = nil
        noticedLogins[tabID] = nil
      }
    }
    cancelHide(tabID)
    suggestions[tabID] = nil
    reportedForms[tabID] = nil
    tabsWithLoginFields.remove(tabID)
  }

  /// The save prompt now shows `tabID`'s pending login (`PasswordsSystem.presentSaveModal`).
  public func promptDidShow(for tabID: UUID) {
    promptedSave = pendingSaves[tabID].map { (tabID, $0.host, $0.username) }
  }

  /// Whether closing `tabID` leaves the save prompt for `host` + `username` without a page: `tabID` has that login
  /// pending, or the prompt was shown for it there (`promptDidShow`), and no other tab has it pending. The prompt then
  /// goes with the page rather than staying over the next one (`PasswordsSystem.tabDidClose`). Ask before
  /// `tabDidClose(tabID)`, which forgets the pending save.
  public func isPromptOrphaned(byClosing tabID: UUID, host: String, username: String) -> Bool {
    let pending = pendingSaves[tabID].map { $0.host == host && $0.username == username } ?? false
    let shownFor = promptedSave.map { $0.tabID == tabID && $0.host == host && $0.username == username } ?? false
    guard pending || shownFor else { return false }
    return !pendingSaves.contains { $0.key != tabID && $0.value.host == host && $0.value.username == username }
  }

  public func tabDidClose(_ tabID: UUID) {
    agentSites[tabID] = nil
    noticedLogins[tabID] = nil
    if promptedSave?.tabID == tabID { promptedSave = nil }
    tabDidNavigate(tabID)
    pendingSaves[tabID] = nil
    recentUsernames[tabID] = nil
    declined[tabID] = nil
  }

  /// A page that goes with its save unanswered, handing it to `successor`: a site's sign-in pop-up that closes once its
  /// login is submitted, whose save the page that opened it asks about. Logins declined in it stay declined there; a
  /// save `successor` has pending already is kept. Returns the save `successor` now has from it.
  @discardableResult
  public func tabDidClose(_ tabID: UUID, handingSaveTo successor: UUID) -> PendingSave? {
    let pending = pendingSaves[tabID]
    let wasPrompted = promptedSave?.tabID == tabID
    if let declinedHere = declined[tabID] { declined[successor, default: []].formUnion(declinedHere) }
    tabDidClose(tabID)
    guard let pending, pendingSaves[successor] == nil else { return nil }
    pendingSaves[successor] = pending
    if wasPrompted { promptedSave = (successor, pending.host, pending.username) }
    return pending
  }

  /// A username as the "already saved?" check compares it: sites take an email in any case, and an imported login can
  /// keep spaces the page's field trims.
  nonisolated static func usernameKey(_ username: String) -> String {
    username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  static func originString(_ url: URL) -> String? {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", let host = url.host?.lowercased() else { return nil }
    let defaultPort = scheme == "https" ? 443 : 80
    if let port = url.port, port != defaultPort { return "\(scheme)://\(host):\(port)" }
    return "\(scheme)://\(host)"
  }
}
