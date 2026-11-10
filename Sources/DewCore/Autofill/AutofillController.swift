import CoreGraphics
import Foundation
import Observation

/// Engine-agnostic core of address autofill, built like `PasswordsController`: turns the address script's messages
/// into per-tab state (the suggestions list under a focused address field, a pending "Save address?") and fills through
/// `AutofillPageScript.dispatchScript`.
///
/// Rules (bodies are untrusted, `origin` / `isMainFrame` come from the engine), the passwords' own:
/// - nothing happens unless Dew is the default password manager (`isActive`; an extension password manager brings its
///   own autofill);
/// - suggestions / fills only for http(s) frames of the same site as the tab's main frame; a fill targets the exact
///   frame origin and token that reported the field and needs a user action (click / ⏎ on a suggestion);
/// - a save is asked only while the store can save (an account owns the open data), for a postal address that isn't
///   saved already, and "Not now" isn't asked again in that tab.
@MainActor
@Observable
public final class AutofillController {
  public struct Suggestion: Equatable, Sendable {
    public var token: String
    public var frameOrigin: String
    public var isMainFrame: Bool
    public var pageHost: String
    public var kind: AutofillKind
    /// The focused field's type (`autocomplete` name).
    public var field: String
    /// Field rect in CSS px of its frame's viewport.
    public var rect: CGRect
    public var devicePixelRatio: Double
    /// Sub-frame position in the page (CSS px), from the top frame; `.zero` for the main frame.
    public var frameOffset: CGPoint?
    public var addresses: [SavedAddress]
    /// Highlighted row (entries, then "Manage addresses…"); -1 none.
    public var selectedIndex: Int
    public var visible: Bool

    public var rowCount: Int { addresses.count + 1 }

    /// Field rect in the page's CSS px (frame offset applied); nil while a sub-frame's offset is unknown.
    public var pageRect: CGRect? {
      if isMainFrame { return rect }
      guard let frameOffset else { return nil }
      return rect.offsetBy(dx: frameOffset.x, dy: frameOffset.y)
    }
  }

  /// "Save address?" (new) or "Update address?" (`original` is the saved entry `address` replaces).
  public struct PendingSave: Equatable, Sendable {
    public var address: SavedAddress
    public var original: SavedAddress?
    /// What the page sent ("Not now" remembers it).
    public var submitted: SavedAddress
    public var isUpdate: Bool { original != nil }
  }

  public enum RowAction: Equatable, Sendable {
    case fill(SavedAddress)
    case manage(AutofillKind)
  }

  // MARK: State

  public private(set) var suggestions: [UUID: Suggestion] = [:]
  public private(set) var pendingSaves: [UUID: PendingSave] = [:]
  /// Bumped whenever saved entries change (views reload lists).
  public private(set) var revision = 0
  public var isActive: Bool

  @ObservationIgnored public let store: any AutofillStore
  @ObservationIgnored private var offsets: [String: CGPoint] = [:]
  @ObservationIgnored private var hideTasks: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored private var cachedAddresses: [SavedAddress]?
  @ObservationIgnored private var failedReadAt: Date?
  /// Addresses the user declined to save in a tab ("Not now"), by contents: not offered again until the tab closes.
  @ObservationIgnored private var declined: [UUID: Set<[String]>] = [:]

  // MARK: Hooks (app)

  /// Evaluate JS in a tab's main frame.
  @ObservationIgnored public var runScript: (UUID, String) -> Void = { _, _ in }
  /// Current main-frame URL of a tab.
  @ObservationIgnored public var mainFrameURL: (UUID) -> URL? = { _ in nil }
  /// A row was chosen (click / ⏎): the app fills (`fill(tabID:address:)`) or opens Settings.
  @ObservationIgnored public var onRowAction: (UUID, RowAction) -> Void = { _, _ in }
  /// A save / update prompt is pending for a tab.
  @ObservationIgnored public var onPendingSave: (UUID, PendingSave) -> Void = { _, _ in }
  /// Whether the password manager's list shows in the tab (an email field can be both): it goes first.
  @ObservationIgnored public var otherListVisible: (UUID) -> Bool = { _ in false }
  @ObservationIgnored public var blurDelay: Duration = .milliseconds(250)
  @ObservationIgnored public var now: () -> Date = Date.init
  @ObservationIgnored public var retryAfterFailedRead: TimeInterval = 60

  public init(store: any AutofillStore, isActive: Bool = true) {
    self.store = store
    self.isActive = isActive
  }

  // MARK: Saved entries

  /// Every saved address, cached until `storeDidChange()`; a refused read lists nothing for `retryAfterFailedRead`.
  public func allAddresses() -> [SavedAddress] {
    if let cachedAddresses { return cachedAddresses }
    if let failedReadAt, now().timeIntervalSince(failedReadAt) < retryAfterFailedRead { return [] }
    do {
      let all = try store.addresses()
      cachedAddresses = all
      failedReadAt = nil
      return all
    } catch {
      failedReadAt = now()
      return []
    }
  }

  public func storeDidChange() {
    cachedAddresses = nil
    failedReadAt = nil
    revision += 1
  }

  /// What the list shows for an entry in a field of `type`: its value there ("Jane Appleseed", "12 Main St"), or "".
  public static func value(of address: SavedAddress, for type: String) -> String {
    let a = address.trimmed
    let names = a.fullName.split(whereSeparator: \.isWhitespace).map(String.init)
    switch type {
    case "name": return a.fullName
    case "given-name": return names.count > 1 ? names.dropLast().joined(separator: " ") : a.fullName
    case "additional-name": return names.count > 2 ? names.dropFirst().dropLast().joined(separator: " ") : ""
    case "family-name": return names.count > 1 ? names.last ?? "" : ""
    case "organization": return a.company
    case "street-address", "address-line1", "street-name", "house-number": return a.streetLines.first ?? ""
    case "address-line2", "apartment": return a.streetLines.dropFirst().first ?? ""
    case "address-line3": return a.streetLines.dropFirst(2).joined(separator: " ")
    case "address-level1": return a.region
    case "address-level2": return a.city
    case "postal-code": return a.postcode
    case "country": return a.country
    case "tel", "tel-national", "tel-country-code", "tel-area-code", "tel-local", "tel-local-prefix", "tel-local-suffix": return a.phone
    case "email": return a.email
    default: return ""
    }
  }

  // MARK: Messages

  /// Handles a `didReceiveScriptMessage`; returns false for other message names.
  @discardableResult
  public func handle(name: String, body: String, origin: URL?, isMainFrame: Bool, tabID: UUID) -> Bool {
    guard name == AutofillPageScript.messageName else { return false }
    guard isActive, let message = AutofillPageMessage.decode(body), let origin, let frameHost = SiteMatching.host(of: origin),
          let frameOrigin = PasswordsController.originString(origin) else { return true }
    switch message {
    case let .focus(token, kind, field, rect, dpr, empty):
      guard empty, !otherListVisible(tabID) else { hide(tabID: tabID, token: token); return true }
      guard let pageHost = SiteMatching.host(of: mainFrameURL(tabID)), SiteMatching.sameSite(pageHost, frameHost) else { return true }
      cancelHide(tabID)
      let addresses = allAddresses().filter { !Self.value(of: $0, for: field).isEmpty }
      guard !addresses.isEmpty else { hide(tabID: tabID, token: token); return true }
      let previous = suggestions[tabID]
      suggestions[tabID] = Suggestion(
        token: token, frameOrigin: frameOrigin, isMainFrame: isMainFrame, pageHost: pageHost, kind: kind, field: field, rect: rect,
        devicePixelRatio: dpr, frameOffset: isMainFrame ? .zero : offsets[token], addresses: addresses,
        selectedIndex: previous?.token == token && previous?.visible == true ? previous!.selectedIndex : 0, visible: true)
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
      case .up: suggestion.selectedIndex = max(-1, suggestion.selectedIndex - 1)
      case .down: suggestion.selectedIndex = (suggestion.selectedIndex + 1) % suggestion.rowCount
      case .escape: hide(tabID: tabID, token: token); return true
      case .enter: selectRow(tabID: tabID, index: suggestion.selectedIndex); return true
      }
      suggestions[tabID] = suggestion
      sendListState(tabID)

    case let .offset(token, x, y):
      guard isMainFrame else { return true }
      offsets[token] = CGPoint(x: x, y: y)
      if offsets.count > 32 { offsets.removeAll(); offsets[token] = CGPoint(x: x, y: y) }
      if var suggestion = suggestions[tabID], suggestion.token == token, !suggestion.isMainFrame {
        suggestion.frameOffset = CGPoint(x: x, y: y)
        suggestions[tabID] = suggestion
      }

    case let .submitAddress(_, submitted):
      guard store.canSave, submitted.isPostalAddress else { return true }
      let key = SavedAddress.contentKey(submitted)
      guard declined[tabID]?.contains(key) != true else { return true }
      let saved = allAddresses()
      if saved.contains(where: { $0.sameContents(as: submitted) }) { return true }
      let pending: PendingSave
      if let original = saved.first(where: { $0.isSamePlace(as: submitted) }) {
        let merged = original.merging(submitted)
        if merged.sameContents(as: original) { return true }
        pending = PendingSave(address: merged, original: original, submitted: submitted)
      } else {
        pending = PendingSave(address: submitted, original: nil, submitted: submitted)
      }
      if pendingSaves[tabID] == pending { return true }
      pendingSaves[tabID] = pending
      onPendingSave(tabID, pending)
    }
    return true
  }

  // MARK: Suggestions

  /// Click on a row, or ⏎ on the highlighted one.
  public func selectRow(tabID: UUID, index: Int) {
    guard let suggestion = suggestions[tabID], suggestion.visible else { return }
    let action: RowAction
    if let address = suggestion.addresses[safe: index] {
      action = .fill(address)
    } else if index == suggestion.addresses.count {
      action = .manage(suggestion.kind)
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
    let payload = AutofillPageScript.DispatchPayload.list(origin: suggestion.frameOrigin, token: suggestion.token, showing: suggestion.visible,
                                                          highlighted: suggestion.visible && suggestion.selectedIndex >= 0)
    runScript(tabID, AutofillPageScript.dispatchScript(payload))
  }

  // MARK: Fill

  public enum FillError: Error, Equatable, Sendable { case noField, notSameSite }

  /// Fills `address` into the form of the field the tab last reported.
  public func fill(tabID: UUID, address: SavedAddress) throws {
    guard let suggestion = suggestions[tabID] else { throw FillError.noField }
    guard let pageURL = mainFrameURL(tabID), let pageOrigin = PasswordsController.originString(pageURL), let pageHost = SiteMatching.host(of: pageURL),
          let frameHost = SiteMatching.host(of: URL(string: suggestion.frameOrigin)), SiteMatching.sameSite(pageHost, frameHost) else {
      throw FillError.notSameSite
    }
    runScript(tabID, AutofillPageScript.dispatchScript(.fill(origin: suggestion.frameOrigin, pageOrigin: pageOrigin, token: suggestion.token,
                                                             kind: .address, values: AutofillValues.values(for: address))))
  }

  // MARK: Save prompt

  /// "Save" / "Update" in the prompt.
  public func confirmSave(tabID: UUID) throws {
    guard let pending = pendingSaves[tabID] else { return }
    try store.saveAddress(pending.address)
    pendingSaves[tabID] = nil
    storeDidChange()
  }

  /// "Not now": forget the prompt and don't offer this address again in the tab.
  public func dismissSave(tabID: UUID) {
    if let pending = pendingSaves[tabID] {
      declined[tabID, default: []].insert(SavedAddress.contentKey(pending.submitted))
    }
    pendingSaves[tabID] = nil
  }

  // MARK: Tab lifecycle

  /// Main-frame navigation committed: fields and suggestions belong to the old document (pending saves stay).
  public func tabDidNavigate(_ tabID: UUID) {
    cancelHide(tabID)
    suggestions[tabID] = nil
  }

  public func tabDidClose(_ tabID: UUID) {
    tabDidNavigate(tabID)
    pendingSaves[tabID] = nil
    declined[tabID] = nil
  }
}
