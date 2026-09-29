import AppKit
import Observation
import DewCore
import SwiftUI

/// The extensions UX on top of the engine's `ExtensionsController`: activation/pin model, title-row
/// cluster, manager side view, launcher, popup presentation and the Web Store install prompt.
///
/// Wiring: create once after `CommandSystem`, set the closures below, put
/// `titleRowCluster(workspaceID:rowWidth:rowHovered:gear:)` in each workspace title row, show `managerView()` for the
/// `.extensions` side view and `sidePopupView()` while `sidePopupExtensionID != nil`, and call `workspaceDidChange()` /
/// `activeTabDidChange()`.
@MainActor
@Observable
final class ExtensionsSystem {
  enum Placement: Equatable { case side, center }

  struct PopupSession {
    var extensionID: String
    var placement: Placement
    var handle: (any BrowserHandle)?
    /// Content size reported by the popup page (min 50×50, max 800×600).
    var contentSize = CGSize(width: 300, height: 200)
  }

  @ObservationIgnored let commands: CommandSystem
  @ObservationIgnored let controller: any ExtensionsController
  let model: ExtensionsModel
  private(set) var popup: PopupSession?
  /// Pending Web Store install shown in the Dew prompt.
  @ObservationIgnored private(set) var pendingInstall: (any ExtensionInstallRequest)?
  @ObservationIgnored private let iconDirectory: URL
  @ObservationIgnored private var icons: [String: NSImage] = [:]
  @ObservationIgnored private var popupDelegate: ExtensionPopupDelegate?
  /// Defaults chosen before their extension was installed (adopted when the install completes).
  @ObservationIgnored var pendingDefaultIDs: Set<String> = []

  // MARK: App hooks (set by the shell)

  /// The page the extension acts on (active tab's browser).
  @ObservationIgnored var activeBrowser: () -> (any BrowserHandle)? = { nil }
  /// Right panel currently shows a split-screen web page (popups then open centered).
  @ObservationIgnored var isRightPanelShowingSplitPage: () -> Bool = { false }
  /// Key window is a mini-window (popups then open centered).
  @ObservationIgnored var isKeyWindowMiniWindow: () -> Bool = { false }
  /// Show/hide the right panel on the docked popup. `nil` → the shell can't dock popups: they open centered.
  @ObservationIgnored var setSidePopupVisible: ((Bool) -> Void)?
  /// Show the left panel (floating) before the "New extension!" popover when it's hidden.
  @ObservationIgnored var revealLeftPanel: () -> Void = {}
  /// Relaunch into the "Workspace Settings" popover of a workspace (overflow menu item).
  @ObservationIgnored var openWorkspaceSettings: (UUID) -> Void = { _ in }

  var env: CommandEnvironment { commands.env }
  var context: any CommandContext { commands.env.context }
  var currentWorkspaceID: UUID? { context.currentWorkspaceID }
  /// Extension shown docked in the right panel.
  var sidePopupExtensionID: String? { popup?.placement == .side ? popup?.extensionID : nil }

  init(commands: CommandSystem, controller: any ExtensionsController, userDataDirectory: URL) {
    self.commands = commands
    self.controller = controller
    self.iconDirectory = userDataDirectory.appendingPathComponent("ExtensionIcons", isDirectory: true)
    self.model = ExtensionsModel(controller: controller,
                                 persistence: JSONFileExtensionSettingsPersistence(url: userDataDirectory.appendingPathComponent("extensions.json")))
    commands.extensions = self
    commands.env.extensions = self
    controller.onChange = { [weak self] in self?.installedDidChange() }
    controller.onInstallRequest = { [weak self] request in self?.presentInstallPrompt(request) }
    // Workspaces with separate cookies have their own Chromium profile: the engine installs the extensions active
    // there (global ∪ workspace scope) into it and keeps it in sync (profile id == workspace id).
    controller.isolatedProfileExtensions = { [weak self] profileID in
      guard let self, let workspace = UUID(uuidString: profileID) else { return [] }
      return self.model.isolatedProfileExtensionIDs(for: workspace)
    }
    model.onSettingsChange = { [weak controller] in controller?.isolatedProfileExtensionsDidChange() }
    writeIcons()
    model.activateDefaultsEverywhere()
    Task { await model.syncChromeEnabledState(for: currentWorkspaceID) }
  }

  /// The default password manager / ad blocker runs in every workspace; Chrome's enable state follows.
  func activateDefaultsEverywhere() {
    guard !model.activateDefaultsEverywhere().isEmpty else { return }
    Task { await model.syncChromeEnabledState(for: currentWorkspaceID) }
  }

  // MARK: Icons

  func icon(_ id: String) -> NSImage? {
    if let icon = icons[id] { return icon }
    guard let data = model.info(id)?.iconPNG, let image = NSImage(data: data) else { return nil }
    icons[id] = image
    return image
  }

  func iconFileURL(_ id: String) -> URL? {
    let url = iconDirectory.appendingPathComponent("\(id).png")
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  private func writeIcons() {
    try? FileManager.default.createDirectory(at: iconDirectory, withIntermediateDirectories: true)
    for info in model.installed {
      guard let data = info.iconPNG else { continue }
      try? data.write(to: iconDirectory.appendingPathComponent("\(info.id).png"), options: .atomic)
    }
    icons = [:]
  }

  private func installedDidChange() {
    let previousNew = model.newlyInstalledID
    model.reloadInstalled()
    controller.isolatedProfileExtensionsDidChange()
    writeIcons()
    if let popup, model.info(popup.extensionID) == nil { closePopup() }
    activateDefaultsEverywhere()
    guard let id = model.newlyInstalledID, id != previousNew else { return }
    handleNewlyInstalledDefaultCandidate(id)
    if model.newlyInstalledID != nil, !model.isDefault(id) { revealLeftPanel() }
  }

  // MARK: Workspace / tab changes

  /// Workspace switch: docked popups go back to the manager, Chrome enable state follows the workspace scope.
  func workspaceDidChange() {
    closePopup(returnToManager: true)
    Task { await model.syncChromeEnabledState(for: currentWorkspaceID) }
  }

  /// Main tab changed: the docked popup goes back to the manager.
  func activeTabDidChange() {
    if popup?.placement == .side { closePopup(returnToManager: true) }
  }

  // MARK: Popups

  /// Old `togglePopup`: close if open; else open the popup (right panel by default; centered from a mini-window or
  /// when the right panel shows a split page), or run the action for popup-less extensions.
  func togglePopup(_ id: String, placement override: Placement? = nil) {
    if popup?.extensionID == id {
      closePopup(returnToManager: popup?.placement == .side)
      return
    }
    guard let info = model.info(id) else { return }
    guard let tab = activeBrowser() else {
      context.showToast(ToastRequest(title: "Open a page first", subtitle: "\(info.name) acts on the current page.", icon: "puzzlepiece.extension.fill"))
      return
    }
    let dockable = setSidePopupVisible != nil
    let placement = override ?? (dockable && !isKeyWindowMiniWindow() && !isRightPanelShowingSplitPage() ? .side : .center)
    Task { [weak self] in
      guard let self else { return }
      let handle = try? await self.controller.openAction(id, for: tab, presentation: .hosted)
      guard info.hasPopup, let handle else { return }  // popup-less: the engine dispatched action.onClicked
      if self.popup != nil { self.closePopup() }
      let delegate = ExtensionPopupDelegate(system: self, extensionID: id)
      handle.delegate = delegate
      self.popupDelegate = delegate
      self.popup = PopupSession(extensionID: id, placement: placement, handle: handle)
      switch placement {
      case .side: self.setSidePopupVisible?(true)
      case .center: self.env.modals.present(.extensionPopup(extensionID: id))
      }
    }
  }

  /// The popup's browser when `responder` is (inside) its web view (keyboard focus: typing in a popup's field is typing,
  /// not shortcuts).
  func popupBrowser(containing responder: NSResponder) -> (any BrowserHandle)? {
    guard let handle = popup?.handle, var view = responder as? NSView else { return nil }
    let root = handle.view
    while true {
      if view === root { return handle }
      guard let parent = view.superview else { return nil }
      view = parent
    }
  }

  /// Send the popup between the right panel and the centered card.
  func movePopup(to placement: Placement) {
    guard var session = popup, session.placement != placement else { return }
    if placement == .center {
      setSidePopupVisible?(false)
      session.placement = .center
      popup = session
      env.modals.present(.extensionPopup(extensionID: session.extensionID))
    } else if setSidePopupVisible != nil {
      session.placement = .side
      popup = session
      if env.modals.modal == .extensionPopup(extensionID: session.extensionID) { env.modals.dismiss() }
      setSidePopupVisible?(true)
    }
  }

  func closePopup(returnToManager: Bool = false) {
    guard let session = popup else { return }
    popup = nil
    popupDelegate = nil
    session.handle?.close(force: true)
    switch session.placement {
    case .center:
      if env.modals.modal == .extensionPopup(extensionID: session.extensionID) { env.modals.dismiss() }
    case .side:
      setSidePopupVisible?(false)
      if returnToManager, context.chrome.sideView != .extensions { context.toggleSideView(.extensions) }
    }
  }

  func popupContentSizeDidChange(_ size: CGSize) {
    guard var session = popup else { return }
    session.contentSize = CGSize(width: min(max(size.width, 50), 800), height: min(max(size.height, 50), 600))
    popup = session
  }

  // MARK: Install prompt (Web Store "Add to Dew")

  private func presentInstallPrompt(_ request: any ExtensionInstallRequest) {
    pendingInstall?.respond(install: false)
    pendingInstall = request
    let icon: IconSpec
    if let data = request.iconPNG {
      let url = iconDirectory.appendingPathComponent("pending-\(request.extensionID).png")
      try? FileManager.default.createDirectory(at: iconDirectory, withIntermediateDirectories: true)
      try? data.write(to: url, options: .atomic)
      icon = .image(url, fallback: "puzzlepiece.extension.fill")
    } else {
      icon = .symbol("puzzlepiece.extension.fill")
    }
    env.modals.present(.installExtensionPrompt(extensionName: request.name, icon: icon, isTest: false))
  }

  /// "Only add to <workspace>" / "Add to all workspaces" / "Cancel".
  func answerInstall(_ scope: ExtensionScope?) {
    guard let request = pendingInstall else { return }
    pendingInstall = nil
    env.modals.dismiss()
    if let scope {
      // Installing the chosen default password manager / ad blocker: active everywhere, whichever button.
      model.expectInstall(request.extensionID, scope: pendingDefaultIDs.contains(request.extensionID) ? .global : scope)
      request.respond(install: true)
    } else {
      request.respond(install: false)
    }
  }

  // MARK: Unpacked

  func loadUnpacked() {
    let panel = NSOpenPanel()
    panel.title = "Select the extension directory"
    panel.message = "Please select the directory containing your unpacked extension"
    panel.prompt = "Select"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
      do {
        let id = try await controller.loadUnpacked(at: url)
        model.reloadInstalled()
        model.newlyInstalledID = id
        installedDidChange()
      } catch {
        env.modals.present(.modalAlert(ModalContent(title: "Something went wrong…", icon: .symbol("exclamationmark.triangle.fill"),
                                                    text: "Try again later."), large: false))
      }
    }
  }

  // MARK: Actions used by the views

  func openOptions(_ id: String) {
    guard let url = model.info(id)?.optionsURL else { return }
    context.createTab(url: url, options: TabOpenOptions())
  }

  func openWebStore() {
    context.createTab(url: URL(string: "https://chromewebstore.google.com/category/extensions")!, options: TabOpenOptions())
  }

  func toggleManager() { env.run(.toggleExtensionsManager) }

  func workspace(_ id: UUID?) -> WorkspaceSummary? { id.flatMap { id in context.workspaces.first { $0.id == id } } }

  func workspaceLabel(_ id: UUID?) -> String? { workspace(id).map { IconText.titleWithIcon($0) } }
}

extension ExtensionsSystem: ExtensionCommandHandling {
  var activeExtensionSummaries: [ExtensionSummary] {
    model.activeExtensions(in: currentWorkspaceID).map { info in
      ExtensionSummary(id: info.id, name: info.name, iconURL: iconFileURL(info.id), hasPopup: info.hasPopup)
    }
  }

  func toggleExtensionPopup(_ extensionID: String) { togglePopup(extensionID) }

  func importUnpackedExtension() { loadUnpacked() }

  var defaultPasswordManagerExtensionID: String? {
    let id = currentPasswordManager
    guard id != ExtensionDefaults.builtIn, id != ExtensionDefaults.off, model.isActive(id, in: currentWorkspaceID) else { return nil }
    return id
  }

  func modalDidChange(from oldValue: Modal?, to newValue: Modal?) {
    guard case .extensionPopup(let id) = oldValue, newValue != oldValue, let session = popup, session.extensionID == id,
          session.placement == .center else { return }
    popup = nil
    popupDelegate = nil
    session.handle?.close(force: true)
  }
}

/// Popup page lifecycle: `window.close()` closes the card, links open as Dew tabs, content size drives the card.
@MainActor
final class ExtensionPopupDelegate: BrowserHandleDelegate {
  weak var system: ExtensionsSystem?
  let extensionID: String

  init(system: ExtensionsSystem, extensionID: String) {
    self.system = system
    self.extensionID = extensionID
  }

  func browserDidUpdateState(_ browser: any BrowserHandle, changed: BrowserState.Fields) {
    guard changed.contains(.loading), !browser.state.isLoading else { return }
    measure(browser)
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 300_000_000)
      self?.measure(browser)
    }
  }

  private func measure(_ browser: any BrowserHandle) {
    Task { @MainActor [weak self] in
      let script = "[Math.ceil(document.documentElement.scrollWidth), Math.ceil(document.documentElement.scrollHeight)]"
      guard let json = try? await browser.evaluateJavaScript(script),
            let array = try? JSONDecoder().decode([Double].self, from: Data(json.utf8)), array.count == 2 else { return }
      self?.system?.popupContentSizeDidChange(CGSize(width: array[0], height: array[1]))
    }
  }

  func browserDidRequestClose(_ browser: any BrowserHandle) { system?.closePopup(returnToManager: true) }

  func browser(_ browser: any BrowserHandle, willOpen url: URL?, disposition: OpenDisposition, features: PopupFeatures, userGesture: Bool) -> OpenDecision {
    // Old behaviour: links from a popup open as a Dew tab in the current workspace and the popup closes.
    guard let url, let system else { return .block }
    system.context.createTab(url: url, options: TabOpenOptions())
    system.closePopup()
    return .handled
  }
}
