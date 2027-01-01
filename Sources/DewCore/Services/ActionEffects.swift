import Foundation

/// Toast request produced by model actions (rendered by the app's toast center).
public struct ActionToast: Sendable {
  public enum Sentiment: Sendable { case positive, negative, neutral }
  public var title: String
  public var subtitle: String?
  /// SF Symbol (or emoji) shown on the left.
  public var icon: String
  public var sentiment: Sentiment
  /// Main-area (accent) vs side-area (accentAlt) coloring.
  public var primary: Bool
  /// Shows the "Undo ⌘Z / z" affordance.
  public var showsUndo: Bool
  public var sticky: Bool
  public var actionTitle: String?
  public var action: (@MainActor @Sendable () -> Void)?
  /// Shown again under the same id, it takes the place of the one on screen rather than stacking a second.
  public var id: String?
  /// Its ✕ even while it goes away by itself. Nil: only a sticky one has it.
  public var showsDismissButton: Bool?

  public init(title: String, subtitle: String? = nil, icon: String = "bell.circle.fill", sentiment: Sentiment = .neutral,
              primary: Bool = true, showsUndo: Bool = false, sticky: Bool = false,
              actionTitle: String? = nil, action: (@MainActor @Sendable () -> Void)? = nil, id: String? = nil,
              showsDismissButton: Bool? = nil) {
    self.title = title; self.subtitle = subtitle; self.icon = icon; self.sentiment = sentiment; self.primary = primary
    self.showsUndo = showsUndo; self.sticky = sticky; self.actionTitle = actionTitle; self.action = action; self.id = id
    self.showsDismissButton = showsDismissButton
  }
}

/// A "sensitive operation" confirmation modal.
public struct ConfirmationRequest: Sendable {
  public struct Button: Sendable {
    public enum Style: Sendable { case main, secondary, cancel, danger }
    public var title: String
    public var style: Style
    public var keyboardShortcut: [String]?
    /// More ways to give this answer, in its ⌄ (a split button, design rule K5: "Keep loaded and don't ask again"). The
    /// list leads with this button's own answer, ticked.
    public var more: [Answer]
    public var action: @MainActor @Sendable () -> Void
    public init(title: String, style: Style, keyboardShortcut: [String]? = nil, more: [Answer] = [],
                action: @escaping @MainActor @Sendable () -> Void) {
      self.title = title; self.style = style; self.keyboardShortcut = keyboardShortcut; self.more = more; self.action = action
    }
  }
  /// One row of a button's ⌄: its words and what it does.
  public struct Answer: Sendable {
    public var title: String
    public var action: @MainActor @Sendable () -> Void
    public init(title: String, action: @escaping @MainActor @Sendable () -> Void) {
      self.title = title; self.action = action
    }
  }
  public var title: String
  public var message: String
  /// SF Symbol name or emoji.
  public var icon: String
  public var buttons: [Button]
  /// Mirror the icon.
  public var flipsIcon: Bool
  /// A list under the message, left-aligned (what the confirmation is about: Tidy's pages that could go).
  public var items: [Item]
  public struct Item: Sendable, Hashable {
    /// SF Symbol name.
    public var icon: String
    public var title: String
    public var detail: String?
    public init(icon: String, title: String, detail: String? = nil) {
      self.icon = icon; self.title = title; self.detail = detail
    }
  }
  /// The most rows the list shows; the others are counted under it ("and 12 more"), so the buttons stay on screen.
  public static let shownItemLimit = 8
  /// The rows shown, and how many more there are.
  public var shownItems: (items: [Item], more: Int) {
    items.count <= Self.shownItemLimit ? (items, 0) : (Array(items.prefix(Self.shownItemLimit - 1)), items.count - Self.shownItemLimit + 1)
  }
  /// Dropped without a button (Esc, a click beside it, the window closing): what that answers. Nil answers nothing.
  public var onDismiss: (@MainActor @Sendable () -> Void)?
  /// Only the person says yes, in Dew: `dew dialog` (an agent, a script) may turn it down but never press its other
  /// buttons ("Keep loaded": a choice about this Mac's memory), and a button's ⌄ opens only for the person.
  public var personOnly: Bool
  /// Its two buttons share the row equally, the main one on the right (design rule K3); off, as before, they sit at
  /// their own widths.
  public var buttonsShareRow: Bool
  /// The icon in the danger color, for a destructive confirm (design rule K8); off, the accent, as before.
  public var iconIsDanger: Bool
  public init(title: String, message: String, icon: String, flipsIcon: Bool = false, items: [Item] = [], buttons: [Button],
              personOnly: Bool = false, buttonsShareRow: Bool = false, iconIsDanger: Bool = false,
              onDismiss: (@MainActor @Sendable () -> Void)? = nil) {
    self.title = title; self.message = message; self.icon = icon; self.flipsIcon = flipsIcon; self.items = items; self.buttons = buttons
    self.personOnly = personOnly; self.buttonsShareRow = buttonsShareRow; self.iconIsDanger = iconIsDanger; self.onDismiss = onDismiss
  }
}

/// An answer given once: a second (a double click, Return after the click, a drop after a button) does nothing, so a
/// continuation behind it is never resumed twice.
@MainActor
public final class OnceAnswer<Value: Sendable> {
  private var continuation: CheckedContinuation<Value, Never>?
  public init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }
  /// False when it was already answered.
  @discardableResult
  public func answer(_ value: Value) -> Bool {
    guard let continuation else { return false }
    self.continuation = nil
    continuation.resume(returning: value)
    return true
  }
}

/// Side effects of model actions that live in the app layer. Default implementations are no-ops so actions are
/// testable without UI.
@MainActor
public protocol ActionEffects: AnyObject {
  func present(toast: ActionToast)
  /// Registers an undoable action (⌘Z / z). `title` is its toast's ("Marked as done"); `menuName` what Edit ▸ Undo calls
  /// it ("Mark as Done": "Undo Mark as Done"). `stack` chains it with the previous one (one undo = batch). `scope`: what
  /// it acts on, so another Mac's deletes drop only the steps they break (`UndoStack.drop`); `.unknown` when unsure.
  func registerUndo(title: String, menuName: String?, stack: Bool, scope: UndoScope, undo: @escaping @MainActor () -> Void,
                    cleanup: (@MainActor () -> Void)?)
  func present(confirmation: ConfirmationRequest)
  func dismissModal()
  /// Drop the tab's engine browser (done / suspend / archive).
  func unload(_ tab: BrowserTab)
  /// `tab`'s workspace is archived or deleted, `tab` just unloaded: its pop-ups close with it, as a closed page's do. An
  /// Undo loads the page again, which no longer knows a pop-up it opened before.
  func closePopups(ofUnloaded tab: BrowserTab)
  /// Free (unload) by hand, or its workspace archived or deleted: the page's Peek, drawn or waiting with it, closes first,
  /// with no toast or Undo of its own (nothing is left to show it over), before its pane lets the page go.
  /// `comesBack`: the workspace can (Undo, unarchive), and the Peek opens again with it, once its page shows.
  func closePeekQuietly(of tab: BrowserTab, comesBack: Bool)
  /// The person unloaded a page that was selected in `workspace`. If that leaves the window with no selected page,
  /// reveal its sidebar so the page list remains visible.
  func showSidebarAfterUnload(in workspace: Workspace)
  /// The title history last saw the page at `url` with, nil when it has none: a pinned page's name once it's back at its
  /// pinned address with no page to read one from (`BrowserActions.sendPinnedPageHome`).
  func lastTitle(for url: URL) -> String?
  /// Free (unload) by hand on a favorite open in a window other than the active one (the active window's is the library's
  /// `activeFavorite`): that window closes it, and the workspace it shows is returned. Nil when no other window has it open.
  func closeFavoriteInOtherWindow(_ tab: BrowserTab) -> Workspace?
  /// Favorite `tab` is open in a window other than the active one.
  func isFavoriteOpenInOtherWindow(_ tab: BrowserTab) -> Bool
  /// Its Undo: the window other than the active one that shows `workspace`, with no favorite open, opens favorite `tab`
  /// again. False when no window does.
  func reopenFavoriteInOtherWindow(_ tab: BrowserTab, showing workspace: Workspace) -> Bool
  /// A workspace's Chromium profile changed (its profile, Incognito): its open pages move to the new profile
  /// (`TabRuntime.workspaceProfileDidChange`).
  func workspaceProfileDidChange(_ workspace: Workspace)
  /// A deleted profile's cookies and site data go (`BrowserEngine.deleteProfileData`), once its pages have left it.
  func deleteProfileData(_ profile: ProfileKind)
  /// A workspace was put on a profile whose other workspaces have "always open in" rules: offer to move them to it
  /// (`BrowserActions.linkRuleGroups(movableTo:)`).
  func offerLinkRuleMove(to workspace: Workspace)
  /// Open or close the split-screen side panel (and show the side web view when opening).
  func setSplitScreen(open: Bool)
  /// The split screen is open: the side panel shows, on the Side page (not Dew Agent or another side view).
  var isSplitScreenOpen: Bool { get }
  /// Show the side panel's home (no side page).
  func showSideHome()
  /// What the window's right panel shows now: whether it's out, and its view (the split screen, Dew Agent, Downloads…).
  /// `nil` without a window. A Side New Page keeps it as it takes the panel, to put it back if it leaves unused.
  var rightPanelShown: RightPanelShown? { get }
  /// True while the right panel is open only as a drag-to-split hover preview (`RightPanelState.showHover`), used so
  /// Undo of an actual Side delivery records that the panel was closed before the drag while non-Side drops stay as before.
  var isRightPanelHoverPreview: Bool { get }
  /// True while the right panel is showing or opening a modal view (extension popup or extension side panel).
  var isRightPanelModal: Bool { get }
  /// Puts the right panel back as `shown` says (`rightPanelShown`).
  func restoreRightPanel(_ shown: RightPanelShown)
  /// Updates a saved split/closed return state behind an extension's side panel for the workspace being entered.
  func updateExtensionSidePanelReturn(wantsSideOpen: Bool)
  /// The tab became the active page of its pane in the current workspace.
  func didActivate(_ tab: BrowserTab)
  /// The window is about to switch workspaces (before the destination workspace applies its pair/panel state).
  func willSwitchWorkspace(from: Workspace?, to: Workspace)
  /// The current workspace changed.
  func didSwitchWorkspace(from: Workspace?, to: Workspace)
  /// Every chat, asked for by name: Ask Dew opens on its list.
  func showAllChats()
  /// Chat `id` on the side: Ask Dew opens on it.
  func showChat(_ id: UUID)
  /// Open these tabs as mini-windows (pop-outs), cascaded: from `point` (screen coordinates), where they were let go
  /// outside their window; nil: from the middle of the display in use.
  func openMiniWindows(for tabs: [BrowserTab], at point: CGPoint?)
  /// A browser window on `workspace`: the one showing it brought forward, else a new one at `frame` (Undo of ⌘W's close).
  func showWindow(on workspace: Workspace, frame: CGRect?)
  /// A new browser window on `workspace`, made for pages torn off into it (`BrowserActions.openInNewWindow`): at `frame`
  /// (screen coordinates), else cascaded from the active window. Its pages in a mini-window come into it.
  func openNewWindow(on workspace: Workspace, frame: CGRect?)
  /// Undo of `openNewWindow(on:frame:)`: closes the window it opened for `workspace`, whatever that window shows by now
  /// (the Undo's pages going back can switch it to their workspace), unless it's the last one.
  func closeNewWindow(openedFor workspace: Workspace)
  /// Open the command bar ("Lazy Search") for a fresh New Page (main or side).
  func openCommandBarForNewPage(inSide: Bool)
  /// Pages just moved to another workspace, or back by an Undo (`BrowserActions.moveTab`): the ones whose browser is in
  /// another cookie jar than their workspace's now open again there. Returns whether one did.
  func reopenInWorkspaceProfile(_ tabs: [BrowserTab]) -> Bool
  /// The undo stack's `changeCount` (up with every step registered and every undo), `nil` without one: a run of ⌥J / ⌥K
  /// stays one step only while it hasn't moved (`BrowserActions.movePages`).
  var undoChangeCount: Int? { get }
  /// Takes the step on top off the undo stack, running neither its undo nor its cleanup: a keyboard move that put
  /// everything back where that step started (`BrowserActions.keyboardMove`).
  func removeLastUndo()
  /// An incognito workspace is gone: the undo steps whose scope `matches` go with it, and their toasts (`UndoStack.forget`).
  func forgetUndo(where matches: (UndoScope) -> Bool)
  /// Before the person's action leaves `pages` (closes them, opens them again in other cookies): a page with unsaved
  /// changes asks first, all of them in one question (`TabRuntime.askBeforeLeaving`). `go` runs at once when none would
  /// ask, after Leave otherwise, and never after Stay.
  func askBeforeLeaving(_ pages: [BrowserTab], _ action: LeaveAction, go: @escaping @MainActor () -> Void)
}

public extension ActionEffects {
  /// A step whose reach isn't given: `.unknown`, dropped on any removal by another Mac.
  func registerUndo(title: String, menuName: String?, stack: Bool, undo: @escaping @MainActor () -> Void, cleanup: (@MainActor () -> Void)?) {
    registerUndo(title: title, menuName: menuName, stack: stack, scope: .unknown, undo: undo, cleanup: cleanup)
  }
}

public extension ActionEffects {
  func present(toast: ActionToast) {}
  func registerUndo(title: String, menuName: String?, stack: Bool, scope: UndoScope, undo: @escaping @MainActor () -> Void,
                    cleanup: (@MainActor () -> Void)?) {}
  func present(confirmation: ConfirmationRequest) {}
  func dismissModal() {}
  func unload(_ tab: BrowserTab) {}
  func closePopups(ofUnloaded tab: BrowserTab) {}
  func closePeekQuietly(of tab: BrowserTab, comesBack: Bool) {}
  func showSidebarAfterUnload(in workspace: Workspace) {}
  func lastTitle(for url: URL) -> String? { nil }
  func closeFavoriteInOtherWindow(_ tab: BrowserTab) -> Workspace? { nil }
  func isFavoriteOpenInOtherWindow(_ tab: BrowserTab) -> Bool { false }
  func reopenFavoriteInOtherWindow(_ tab: BrowserTab, showing workspace: Workspace) -> Bool { false }
  func workspaceProfileDidChange(_ workspace: Workspace) {}
  func deleteProfileData(_ profile: ProfileKind) {}
  func offerLinkRuleMove(to workspace: Workspace) {}
  func setSplitScreen(open: Bool) {}
  var isSplitScreenOpen: Bool { false }
  func showSideHome() {}
  var rightPanelShown: RightPanelShown? { nil }
  var isRightPanelHoverPreview: Bool { false }
  var isRightPanelModal: Bool { false }
  func restoreRightPanel(_ shown: RightPanelShown) {}
  func updateExtensionSidePanelReturn(wantsSideOpen: Bool) {}
  func didActivate(_ tab: BrowserTab) {}
  func willSwitchWorkspace(from: Workspace?, to: Workspace) {}
  func didSwitchWorkspace(from: Workspace?, to: Workspace) {}
  func showAllChats() {}
  func showChat(_ id: UUID) {}
  func openMiniWindows(for tabs: [BrowserTab], at point: CGPoint?) {}
  func openMiniWindows(for tabs: [BrowserTab]) { openMiniWindows(for: tabs, at: nil) }
  func showWindow(on workspace: Workspace, frame: CGRect?) {}
  func openNewWindow(on workspace: Workspace, frame: CGRect?) {}
  func closeNewWindow(openedFor workspace: Workspace) {}
  func openCommandBarForNewPage(inSide: Bool) {}
  func reopenInWorkspaceProfile(_ tabs: [BrowserTab]) -> Bool { false }
  var undoChangeCount: Int? { nil }
  func removeLastUndo() {}
  func forgetUndo(where matches: (UndoScope) -> Bool) {}
  func askBeforeLeaving(_ pages: [BrowserTab], _ action: LeaveAction, go: @escaping @MainActor () -> Void) { go() }
}

/// `base` with `registerUndo` and `removeLastUndo` dropped (`BrowserActions.mutingUndo`: a move that is one undo step of
/// its own). Every other requirement goes to `base`: one left out here would fall to the protocol's no-op default.
@MainActor
final class UndoMutedEffects: ActionEffects {
  let base: any ActionEffects
  init(_ base: any ActionEffects) { self.base = base }
  func present(toast: ActionToast) { base.present(toast: toast) }
  func registerUndo(title: String, menuName: String?, stack: Bool, scope: UndoScope, undo: @escaping @MainActor () -> Void,
                    cleanup: (@MainActor () -> Void)?) {}
  func present(confirmation: ConfirmationRequest) { base.present(confirmation: confirmation) }
  func dismissModal() { base.dismissModal() }
  func unload(_ tab: BrowserTab) { base.unload(tab) }
  func closePopups(ofUnloaded tab: BrowserTab) { base.closePopups(ofUnloaded: tab) }
  func closePeekQuietly(of tab: BrowserTab, comesBack: Bool) { base.closePeekQuietly(of: tab, comesBack: comesBack) }
  func showSidebarAfterUnload(in workspace: Workspace) { base.showSidebarAfterUnload(in: workspace) }
  func lastTitle(for url: URL) -> String? { base.lastTitle(for: url) }
  func closeFavoriteInOtherWindow(_ tab: BrowserTab) -> Workspace? { base.closeFavoriteInOtherWindow(tab) }
  func isFavoriteOpenInOtherWindow(_ tab: BrowserTab) -> Bool { base.isFavoriteOpenInOtherWindow(tab) }
  func reopenFavoriteInOtherWindow(_ tab: BrowserTab, showing workspace: Workspace) -> Bool {
    base.reopenFavoriteInOtherWindow(tab, showing: workspace)
  }
  func workspaceProfileDidChange(_ workspace: Workspace) { base.workspaceProfileDidChange(workspace) }
  func deleteProfileData(_ profile: ProfileKind) { base.deleteProfileData(profile) }
  func offerLinkRuleMove(to workspace: Workspace) { base.offerLinkRuleMove(to: workspace) }
  func setSplitScreen(open: Bool) { base.setSplitScreen(open: open) }
  var isSplitScreenOpen: Bool { base.isSplitScreenOpen }
  func showSideHome() { base.showSideHome() }
  var rightPanelShown: RightPanelShown? { base.rightPanelShown }
  var isRightPanelHoverPreview: Bool { base.isRightPanelHoverPreview }
  var isRightPanelModal: Bool { base.isRightPanelModal }
  func restoreRightPanel(_ shown: RightPanelShown) { base.restoreRightPanel(shown) }
  func updateExtensionSidePanelReturn(wantsSideOpen: Bool) { base.updateExtensionSidePanelReturn(wantsSideOpen: wantsSideOpen) }
  func didActivate(_ tab: BrowserTab) { base.didActivate(tab) }
  func willSwitchWorkspace(from: Workspace?, to: Workspace) { base.willSwitchWorkspace(from: from, to: to) }
  func didSwitchWorkspace(from: Workspace?, to: Workspace) { base.didSwitchWorkspace(from: from, to: to) }
  func showAllChats() { base.showAllChats() }
  func showChat(_ id: UUID) { base.showChat(id) }
  func openMiniWindows(for tabs: [BrowserTab], at point: CGPoint?) { base.openMiniWindows(for: tabs, at: point) }
  func showWindow(on workspace: Workspace, frame: CGRect?) { base.showWindow(on: workspace, frame: frame) }
  func openNewWindow(on workspace: Workspace, frame: CGRect?) { base.openNewWindow(on: workspace, frame: frame) }
  func closeNewWindow(openedFor workspace: Workspace) { base.closeNewWindow(openedFor: workspace) }
  func openCommandBarForNewPage(inSide: Bool) { base.openCommandBarForNewPage(inSide: inSide) }
  func reopenInWorkspaceProfile(_ tabs: [BrowserTab]) -> Bool { base.reopenInWorkspaceProfile(tabs) }
  func askBeforeLeaving(_ pages: [BrowserTab], _ action: LeaveAction, go: @escaping @MainActor () -> Void) {
    base.askBeforeLeaving(pages, action, go: go)
  }
  var undoChangeCount: Int? { base.undoChangeCount }
  func removeLastUndo() {}
  func forgetUndo(where matches: (UndoScope) -> Bool) { base.forgetUndo(where: matches) }
}

/// What a window's right panel shows (`ActionEffects.rightPanelShown`).
public struct RightPanelShown: Equatable, Sendable {
  public var showing: Bool
  public var view: SideViewType
  public init(showing: Bool, view: SideViewType) { self.showing = showing; self.view = view }
}

/// No-op effects (tests / headless).
@MainActor
public final class NoEffects: ActionEffects {
  public init() {}
}

/// Records effects for assertions in tests.
@MainActor
public final class RecordingEffects: ActionEffects {
  public private(set) var toasts: [ActionToast] = []
  public private(set) var confirmations: [ConfirmationRequest] = []
  /// How many times a modal was dismissed (a confirmation's button closing it).
  public private(set) var dismissedModals = 0
  public func dismissModal() { dismissedModals += 1 }
  public private(set) var undoStack: [(title: String, stack: Bool, undo: @MainActor () -> Void)] = []
  /// Each registered step's scope, by its place in `undoStack`.
  public private(set) var undoScopes: [UndoScope] = []
  public private(set) var unloaded: [BrowserTab] = []
  public private(set) var sidebarsShownAfterUnload: [Workspace] = []
  public func showSidebarAfterUnload(in workspace: Workspace) { sidebarsShownAfterUnload.append(workspace) }
  public private(set) var profileChanges: [Workspace] = []
  public private(set) var deletedProfileData: [ProfileKind] = []
  public private(set) var splitScreenOpen: Bool?
  public private(set) var activated: [BrowserTab] = []
  public private(set) var miniWindowRequests: [[BrowserTab]] = []
  public private(set) var miniWindowPoints: [CGPoint?] = []
  /// Each `openNewWindow(on:frame:)`, and each `closeNewWindow(openedFor:)`.
  public private(set) var newWindowRequests: [(workspace: Workspace, frame: CGRect?)] = []
  public private(set) var closedWindows: [Workspace] = []
  public func openNewWindow(on workspace: Workspace, frame: CGRect?) { newWindowRequests.append((workspace, frame)) }
  public func closeNewWindow(openedFor workspace: Workspace) { closedWindows.append(workspace) }
  public private(set) var newPageCommandBarRequests: [Bool] = []
  public private(set) var linkRuleMoveOffers: [Workspace] = []
  public private(set) var reopenRequests: [[BrowserTab]] = []
  /// How many times Ask Dew's list was asked for (`showAllChats`).
  public private(set) var allChatsShown = 0
  /// What `reopenInWorkspaceProfile` answers: whether a page was in another cookie jar and opened again.
  public var reopensPages = false
  /// Per page instead, when set: whether that page's browser opens again (a loaded page in another jar, not a suspended one).
  public var reopensPage: ((BrowserTab) -> Bool)?
  public init() {}
  public func present(toast: ActionToast) { toasts.append(toast) }
  public func showAllChats() { allChatsShown += 1 }
  /// The chats opened on the side, in order (`showChat`).
  public private(set) var chatsShown: [UUID] = []
  public func showChat(_ id: UUID) { chatsShown.append(id) }
  public func registerUndo(title: String, menuName: String?, stack: Bool, scope: UndoScope, undo: @escaping @MainActor () -> Void,
                           cleanup: (@MainActor () -> Void)?) {
    undoStack.append((title, stack, undo))
    undoScopes.append(scope)
    changeCount += 1
  }
  /// As `UndoStack.changeCount`: up with every step registered and every undo.
  public private(set) var changeCount = 0
  public var undoChangeCount: Int? { changeCount }
  /// As `UndoStack.removeLast`: the top step, with the ones stacked under it.
  public func removeLastUndo() {
    guard var last = undoStack.popLast() else { return }
    while last.stack, let next = undoStack.popLast() { last = next }
    undoScopes.removeLast(undoScopes.count - undoStack.count)
    changeCount += 1
  }
  public func present(confirmation: ConfirmationRequest) { confirmations.append(confirmation) }
  public func unload(_ tab: BrowserTab) { unloaded.append(tab) }
  /// What `lastTitle(for:)` answers.
  public var lastTitles: [URL: String] = [:]
  public func lastTitle(for url: URL) -> String? { lastTitles[url] }
  /// The favorites open in windows other than the active one, with the workspace each window shows.
  public var otherWindowsFavorites: [(favorite: BrowserTab, workspace: Workspace)] = []
  public func closeFavoriteInOtherWindow(_ tab: BrowserTab) -> Workspace? {
    guard let index = otherWindowsFavorites.firstIndex(where: { $0.favorite === tab }) else { return nil }
    return otherWindowsFavorites.remove(at: index).workspace
  }
  public func isFavoriteOpenInOtherWindow(_ tab: BrowserTab) -> Bool { otherWindowsFavorites.contains { $0.favorite === tab } }
  public func reopenFavoriteInOtherWindow(_ tab: BrowserTab, showing workspace: Workspace) -> Bool {
    guard !otherWindowsFavorites.contains(where: { $0.workspace === workspace }) else { return false }
    otherWindowsFavorites.append((tab, workspace))
    return true
  }
  public func workspaceProfileDidChange(_ workspace: Workspace) { profileChanges.append(workspace) }
  public func deleteProfileData(_ profile: ProfileKind) { deletedProfileData.append(profile) }
  public var onSetSplitScreen: (@MainActor (Bool) -> Void)?
  public func setSplitScreen(open: Bool) {
    splitScreenOpen = open
    if open {
      isRightPanelHoverPreview = false
      panel = RightPanelShown(showing: true, view: .sideWebView)
    } else {
      panel?.showing = false
    }
    onSetSplitScreen?(open)
  }
  public var isSplitScreenOpen: Bool { splitScreenOpen == true }
  /// How many times the side panel's home was shown (no side page).
  public private(set) var sideHomeShown = 0
  public func showSideHome() { sideHomeShown += 1 }
  /// The right panel as the app would have it: set by the test, moved by `setSplitScreen` and `restoreRightPanel`.
  public var panel: RightPanelShown?
  public var isRightPanelHoverPreview = false
  public var isRightPanelModal = false
  public var rightPanelShown: RightPanelShown? { panel }
  public func restoreRightPanel(_ shown: RightPanelShown) {
    panel = shown
    splitScreenOpen = shown.showing && shown.view == .sideWebView
  }
  public private(set) var extensionSidePanelReturnUpdates: [Bool] = []
  public func updateExtensionSidePanelReturn(wantsSideOpen: Bool) {
    extensionSidePanelReturnUpdates.append(wantsSideOpen)
  }
  public func didActivate(_ tab: BrowserTab) { activated.append(tab) }
  public func openMiniWindows(for tabs: [BrowserTab], at point: CGPoint?) {
    miniWindowRequests.append(tabs)
    miniWindowPoints.append(point)
  }
  public private(set) var windowRequests: [(workspace: Workspace, frame: CGRect?)] = []
  public func showWindow(on workspace: Workspace, frame: CGRect?) { windowRequests.append((workspace, frame)) }
  public func openCommandBarForNewPage(inSide: Bool) { newPageCommandBarRequests.append(inSide) }
  public func offerLinkRuleMove(to workspace: Workspace) { linkRuleMoveOffers.append(workspace) }
  public func reopenInWorkspaceProfile(_ tabs: [BrowserTab]) -> Bool {
    reopenRequests.append(tabs)
    return reopensPage.map { tabs.contains(where: $0) } ?? reopensPages
  }
  /// Each `askBeforeLeaving`: its pages and action.
  public private(set) var leaveAsks: [(pages: [BrowserTab], action: LeaveAction)] = []
  /// On, an action on pages waits for `answerLeave` (a page asked); off, it goes ahead at once (none asked). With no
  /// pages it always goes ahead, as nothing can ask.
  public var pagesAskBeforeLeaving = false
  private var waitingToLeave: (@MainActor () -> Void)?
  public func askBeforeLeaving(_ pages: [BrowserTab], _ action: LeaveAction, go: @escaping @MainActor () -> Void) {
    leaveAsks.append((pages, action))
    if pagesAskBeforeLeaving, !pages.isEmpty { waitingToLeave = go } else { go() }
  }
  /// The person's answer to the waiting question: Leave runs the action, Stay drops it.
  public func answerLeave(_ leave: Bool) {
    let go = waitingToLeave
    waitingToLeave = nil
    if leave { go?() }
  }
  /// Runs the most recent undo (and chained ones), like `UndoStack.undo`: the top step's title, nil with none.
  @discardableResult
  public func performUndo() -> String? {
    if !undoStack.isEmpty { changeCount += 1 }
    let title = undoStack.last?.title
    while let last = undoStack.popLast() {
      undoScopes.removeLast()
      last.undo()
      if !last.stack { break }
    }
    return title
  }
}
