import AppKit
import DewCore
import SwiftUI

extension ExtensionsSystem {
  /// Docked popup for the right panel (show while `sidePopupExtensionID != nil`).
  func sidePopupView() -> some View { ExtensionSidePopupView(system: self) }

  /// An extension's side panel in the right panel (`.modal(.extensionSidePanel)`).
  func sidePanelView(_ extensionID: String) -> some View { ExtensionSidePanelView(system: self, extensionID: extensionID) }

  /// Its icon and name for the side card's toolbar band.
  func sidePanelTitle(_ extensionID: String) -> some View { ExtensionSidePanelTitle(system: self, extensionID: extensionID) }

  /// The popup hanging from its icon in the sidebar. Put it over the pages and the sidebar, below modals.
  func anchoredPopupLayer(windowSize: CGSize, topBarBottom: CGFloat) -> some View {
    ExtensionAnchoredPopupLayer(system: self, windowSize: windowSize, topBarBottom: topBarBottom)
  }
}

/// Embeds a `BrowserHandle`'s view (the engine keeps Chromium in sync with the frame).
///
/// One page, one host at a time: the newest host given a page owns it (`ExtensionBrowserContainer.owner(of:)`), and a
/// host still on screen for a moment after the page moved on (the right panel's content leaving as a docked popup goes
/// back to its icon) never takes it back. Before, the leaving side view took the page back and dropped it when it was
/// taken down, leaving the popup an empty gray card.
struct ExtensionBrowserHost: NSViewRepresentable {
  let handle: any BrowserHandle
  var cornerRadius: CGFloat = 8
  /// Round the bottom corners only (the page under a header).
  var roundsTopCorners = true
  /// Give the page the keyboard when it's put on screen (popups; a side panel coming back with its page doesn't).
  var focusesContent = true

  func makeNSView(context: Context) -> ExtensionBrowserContainer {
    let container = ExtensionBrowserContainer()
    container.wantsLayer = true
    container.layer?.masksToBounds = true
    container.cornerRadius = cornerRadius
    container.roundsTopCorners = roundsTopCorners
    container.take(handle, focus: focusesContent)
    return container
  }

  func updateNSView(_ container: ExtensionBrowserContainer, context: Context) {
    container.cornerRadius = cornerRadius
    container.roundsTopCorners = roundsTopCorners
    let view = handle.view
    guard view.superview !== container else { return }
    // A new page for this host (a side panel's page changing with the page in front), or its own page that no newer
    // host has: take it.
    if container.shown !== view || ExtensionBrowserContainer.owner(of: view).map({ $0 === container }) ?? true {
      container.take(handle, focus: focusesContent)
    }
  }

  static func dismantleNSView(_ container: ExtensionBrowserContainer, coordinator: ()) {
    container.tearDown()
  }
}

/// Layer-clipped (Chromium's compositor layers are rounded too), with a choice of rounded corners.
final class ExtensionBrowserContainer: NSView {
  var cornerRadius: CGFloat = 8 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  var roundsTopCorners = true { didSet { if roundsTopCorners != oldValue { needsLayout = true } } }
  /// The page this container was last given.
  private(set) weak var shown: NSView?

  /// The container each page last went into.
  @MainActor private static let owners = NSMapTable<NSView, ExtensionBrowserContainer>.weakToWeakObjects()
  @MainActor static func owner(of view: NSView) -> ExtensionBrowserContainer? { owners.object(forKey: view) }

  /// Show `handle`'s page here (filling it) and own it.
  func take(_ handle: any BrowserHandle, focus: Bool) {
    let view = handle.view
    // Another page the container showed (a side panel's page changing with the page in front) goes, and is no longer
    // this container's.
    subviews.filter { $0 !== view }.forEach {
      release($0)
      $0.removeFromSuperview()
    }
    view.removeFromSuperview()
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    addSubview(view)
    shown = view
    Self.owners.setObject(self, forKey: view)
    handle.setVisible(true)
    if focus { handle.focusContent() }
  }

  /// Taken down: its views go, and it no longer owns the page it showed.
  func tearDown() {
    subviews.forEach { $0.removeFromSuperview() }
    if let shown { release(shown) }
    shown = nil
  }

  private func release(_ page: NSView) {
    if Self.owner(of: page) === self { Self.owners.removeObject(forKey: page) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let layer else { return }
    layer.cornerRadius = cornerRadius
    layer.cornerCurve = .continuous
    // Corners are named in the layer's own coordinates: its bottom is max Y when it renders flipped.
    let flipped = layer.contentsAreFlipped()
    let bottom: CACornerMask = flipped ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    let top: CACornerMask = flipped ? [.layerMinXMinYCorner, .layerMaxXMinYCorner] : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    layer.maskedCorners = roundsTopCorners ? bottom.union(top) : bottom
  }
}

// MARK: - Anchored popup (hangs from the extension's icon)

/// Where the anchored popup goes: its top just under the icon with the arrow pointing at it, at least
/// `ExtensionsSystem.popupMinWidth` wide (wider pages get their width), kept inside the window. Without its icon on screen
/// it sits under the top bar on the left, without the arrow.
struct ExtensionPopoverLayout: Equatable {
  static let headerHeight: CGFloat = 38
  static let arrowSize = CGSize(width: 20, height: 9)
  static let margin: CGFloat = 8
  /// From the card's left edge to the arrow when the card can start left of the icon.
  static let arrowInset: CGFloat = 28
  static let cornerRadius: CGFloat = 12

  /// The card (header + page) in window coordinates, top-left origin; the arrow sits above it.
  var card: CGRect
  /// The arrow's tip in card coordinates (nil: no arrow).
  var arrowX: CGFloat?
  var page: CGSize
  /// Room for the page in the window (it scrolls past it).
  var maxPage: CGSize

  static func make(anchor: CGRect?, content: CGSize, window: CGSize, topBarBottom: CGFloat) -> Self {
    let anchor = anchor.flatMap { a in
      a.maxX > 0 && a.minX < window.width && a.maxY > 0 && a.minY < window.height ? a : nil
    }
    let top = anchor.map { $0.maxY + arrowSize.height + 2 } ?? topBarBottom + margin
    let maxPage = CGSize(width: max(0, window.width - 2 * margin), height: max(0, window.height - margin - top - headerHeight))
    let width = min(max(ExtensionsSystem.popupMinWidth, content.width), maxPage.width)
    let height = min(content.height, maxPage.height)
    var x = margin
    var arrowX: CGFloat?
    if let anchor {
      x = min(max(margin, anchor.midX - arrowInset), window.width - margin - width)
      let edge = cornerRadius + arrowSize.width / 2
      arrowX = min(max(anchor.midX - x, edge), width - edge)
    }
    return Self(card: CGRect(x: x, y: top, width: width, height: headerHeight + height), arrowX: arrowX,
                page: CGSize(width: width, height: height), maxPage: maxPage)
  }
}

/// The anchored popup over the window: the card, and the monitor closing it on a click elsewhere or Esc.
struct ExtensionAnchoredPopupLayer: View {
  let system: ExtensionsSystem
  let windowSize: CGSize
  let topBarBottom: CGFloat

  var body: some View {
    if let session = system.popup, session.placement == .anchored, let handle = session.handle {
      let anchor = system.popupAnchor
      let layout = ExtensionPopoverLayout.make(anchor: anchor, content: session.contentSize, window: windowSize, topBarBottom: topBarBottom)
      ZStack(alignment: .topLeading) {
        ExtensionPopoverEventMonitor(card: layout.card, anchor: anchor,
                                     blocked: { system.env.modals.modal != nil || system.context.isShowingUIModal }) { refocus in
          system.closePopup(refocusPage: refocus)
        }
        .frame(width: windowSize.width, height: windowSize.height)
        ExtensionPopoverCard(system: system, session: session, handle: handle, layout: layout)
          .offset(x: layout.card.minX, y: layout.card.minY)
      }
      .frame(width: windowSize.width, height: windowSize.height, alignment: .topLeading)
      .onChange(of: layout.maxPage, initial: true) { _, size in system.updatePopupMaxSize(size) }
    }
  }
}

/// Styled like the Workspace Settings popover (palette background, arrow, popover shadow): a slim header (icon, name,
/// send to side, close) over the extension's page, edge to edge. Frosted like the frame from macOS 26, as the popovers
/// are (2026-10-29).
struct ExtensionPopoverCard: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem
  let session: ExtensionsSystem.PopupSession
  let handle: any BrowserHandle
  let layout: ExtensionPopoverLayout

  var body: some View {
    let shape = ExtensionPopoverShape(cornerRadius: ExtensionPopoverLayout.cornerRadius, arrowX: layout.arrowX,
                                      arrowSize: ExtensionPopoverLayout.arrowSize)
    VStack(spacing: 0) {
      header
        .frame(height: ExtensionPopoverLayout.headerHeight)
      Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
      ExtensionBrowserHost(handle: handle, cornerRadius: ExtensionPopoverLayout.cornerRadius, roundsTopCorners: false)
        .frame(width: layout.page.width, height: max(0, layout.page.height - 1))
    }
    .frame(width: layout.card.width, height: layout.card.height, alignment: .top)
    .background {
      if LiquidGlass.isAvailable {
        GlassPanelShadow(shape: shape)
        FrameGlass(fill: theme.background, shape: shape,
                   fillOpacity: palette?.incognito == true ? InkGlass.glassFillOpacity : nil)
      } else {
        shape.fill(theme.background)
          .withElevation(.high)
      }
    }
    .overlay {
      shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
        .allowsHitTesting(false)
    }
    .e2eFrame("extension.popover")
  }

  private var header: some View {
    HStack(spacing: 8) {
      ExtensionPopupIcon(system: system, id: session.extensionID, size: 16)
      Text(system.model.info(session.extensionID)?.name ?? "")
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 4)
      if system.canDockPopup {
        headerButton("rectangle.rightthird.inset.filled", help: "Send to side") { system.movePopup(to: .side) }
          .e2eFrame("extension.popover.sendToSide")
      }
      headerButton("xmark", help: "Close") { system.closePopup(refocusPage: true) }
    }
    .padding(.leading, 12)
    .padding(.trailing, 6)
  }

  private func headerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
    }
    .buttonStyle(.standard(color: .clear, hoveredColor: .primary.opacity(0.08), pressedColor: .primary.opacity(0.05), radius: 6,
                           horizontalPadding: 0, verticalPadding: 0))
    .dewToolTip(help)
    .accessibilityLabel(help)
  }
}

/// A rounded card with an arrow on its top edge pointing up at `arrowX` (drawn above the shape's rect).
struct ExtensionPopoverShape: Shape {
  var cornerRadius: CGFloat
  var arrowX: CGFloat?
  var arrowSize: CGSize

  func path(in rect: CGRect) -> Path {
    let card = Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)
    guard let arrowX else { return card }
    let x = rect.minX + arrowX
    let half = arrowSize.width / 2
    let tipY = rect.minY - arrowSize.height
    var arrow = Path()
    arrow.move(to: CGPoint(x: x - half, y: rect.minY + 1))
    arrow.addCurve(to: CGPoint(x: x - 2, y: tipY + 1), control1: CGPoint(x: x - half + 4, y: rect.minY + 1),
                   control2: CGPoint(x: x - 4, y: tipY + 3))
    arrow.addQuadCurve(to: CGPoint(x: x + 2, y: tipY + 1), control: CGPoint(x: x, y: tipY - 0.5))
    arrow.addCurve(to: CGPoint(x: x + half, y: rect.minY + 1), control1: CGPoint(x: x + 4, y: tipY + 3),
                   control2: CGPoint(x: x + half - 4, y: rect.minY + 1))
    arrow.closeSubpath()
    return card.union(arrow)
  }
}

/// Closes the anchored popup on a click elsewhere in its window (the click still goes through) or on Esc (not while an
/// input method is composing). Covers the window at its origin so event locations convert to window coordinates; never
/// takes clicks itself.
struct ExtensionPopoverEventMonitor: NSViewRepresentable {
  let card: CGRect
  let anchor: CGRect?
  /// A modal or a dialog (permission prompt, a page's alert…) is up: Esc and clicks are its own.
  let blocked: () -> Bool
  let close: (_ refocusPage: Bool) -> Void

  func makeNSView(context: Context) -> MonitorView { update(MonitorView()) }
  func updateNSView(_ view: MonitorView, context: Context) { _ = update(view) }
  static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

  private func update(_ view: MonitorView) -> MonitorView {
    view.card = card
    view.anchor = anchor
    view.blocked = blocked
    view.close = close
    return view
  }

  final class MonitorView: NSView {
    var card = CGRect.zero
    var anchor: CGRect?
    var blocked: () -> Bool = { false }
    var close: (Bool) -> Void = { _ in }
    private var monitor: Any?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard window != nil else { return }
      // Pointer action: none — a click outside closes the popup
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
        guard let self else { return event }
        return self.handle(event)
      }
    }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
      // Esc is its only key: any other goes on before the window and modal checks (`DEW_KEY_PATH_FULL=1`: after them).
      if !KeyPathSwitch.full, event.type == .keyDown, event.keyCode != 53 { return event }
      guard let window, event.window === window, !blocked() else { return event }
      if event.type == .keyDown {
        guard event.keyCode == 53 else { return event }  // Esc
        // Esc during an input method's composition cancels the composition.
        if let input = window.firstResponder as? NSTextInputClient, input.hasMarkedText() { return event }
        close(true)
        return nil
      }
      let point = convert(event.locationInWindow, from: nil)
      // The arrow sits above the card; a click on the icon toggles the popup itself.
      let arrow = ExtensionPopoverLayout.arrowSize.height
      let popover = CGRect(x: card.minX, y: card.minY - arrow, width: card.width, height: card.height + arrow)
      if popover.contains(point) || anchor?.contains(point) == true { return event }
      close(false)
      return event
    }
  }
}

/// Centered popup card (old `ModalView(style: .extension)`): send-to-side button, icon 30 + name, the popup page at
/// its content size (min 50×50), padding 20, radius 18. Positioned by itself (the modal layer gives it no offset). The
/// Lazy Search glass from macOS 26, like the dialogs (2026-10-29).
struct ExtensionPopupCard: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem
  let extensionID: String
  let windowSize: CGSize
  var topBarHeight: CGFloat = 0

  var body: some View {
    if let session = system.popup, session.extensionID == extensionID, let handle = session.handle {
      let size = session.contentSize
      VStack(spacing: 20) {
        ZStack(alignment: .topTrailing) {
          HStack(spacing: 12) {
            ExtensionPopupIcon(system: system, id: extensionID, size: 30)
            Text(system.model.info(extensionID)?.name ?? "")
              .font(.title.bold())
              .lineLimit(2)
              .frame(maxWidth: 220, alignment: .leading)
          }
          .frame(maxWidth: .infinity)
          if system.setSidePopupVisible != nil {
            Button { system.movePopup(to: .side) } label: {
              Image(systemName: "rectangle.rightthird.inset.fill").font(.title2).foregroundColor(.secondary)
            }
            .buttonStyle(.basic)
            .dewToolTip("Send to side")
            .accessibilityLabel("Send to side")
          }
        }
        ExtensionBrowserHost(handle: handle)
          .frame(width: size.width, height: size.height)
          .smoothCornerRadius(8)
      }
      .padding(.vertical, 20)
      .padding(.horizontal, 20)
      .frame(width: size.width + 40)
      .background { if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: 1) } else { theme.background } }
      .panelOverlay(showOverlay: true, cornerRadius: 18)
      .padding(.top, max(0, (windowSize.height - 24 - (size.height + 180)) / 2) + topBarHeight)
    }
  }
}

/// Right-panel popup (old side `ModalView`): "‹ Back" to the manager · name + icon · send-to-center; the page centred
/// at min(panel, content) size.
struct ExtensionSidePopupView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem

  var body: some View {
    if let session = system.popup, session.placement == .side, let handle = session.handle {
      VStack(spacing: 0) {
        HStack {
          Button { system.closePopup(returnToManager: true) } label: {
            HStack(spacing: 4) {
              Image(systemName: "chevron.left")
              Text("Back")
            }
            .font(.body)
          }
          .buttonStyle(.basic)
          Spacer()
          HStack(spacing: 6) {
            Text(system.model.info(session.extensionID)?.name ?? "").lineLimit(2).multilineTextAlignment(.center)
            ExtensionPopupIcon(system: system, id: session.extensionID, size: 20)
          }
          .font(.title2.bold())
          Spacer()
          Button { system.movePopup(to: .anchored) } label: {
            Image(systemName: "rectangle.inset.topleft.filled").font(.title2).foregroundColor(.secondary)
          }
          .buttonStyle(.basic)
          .dewToolTip("Back to its icon")
          .accessibilityLabel("Back to its icon")
          .e2eFrame("extension.side.backToIcon")
        }
        .padding(.vertical, 10)
        GeometryReader { proxy in
          ExtensionBrowserHost(handle: handle)
            .frame(width: min(proxy.size.width, session.contentSize.width), height: min(proxy.size.height, session.contentSize.height))
            .smoothCornerRadius(8)
            .e2eFrame("extension.side.page")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
      }
      .padding(.vertical, 15)
      .padding(.horizontal, 20)
      // On the side panel's glass from macOS 26: no background of its own.
      .background { if !LiquidGlass.isAvailable { theme.background } }
      .smoothCornerRadius(8)
    }
  }
}

/// An extension's side panel (`chrome.sidePanel`) in the right panel: the panel page fills it, as wide as the right panel
/// (Chrome's side panel gives it the column's width, resizable). Its icon and name are on the side card's toolbar band
/// (`ExtensionSidePanelTitle`); closing the right panel closes it (no close button of its own).
struct ExtensionSidePanelView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem
  let extensionID: String

  var body: some View {
    Group {
      if let session = system.sidePanels.shownSession(extensionID) {
        ExtensionBrowserHost(handle: session.handle, cornerRadius: 8, roundsTopCorners: true, focusesContent: false)
          .padding(6)
          .e2eFrame("extension.sidePanel.page")
      } else {
        Color.clear
      }
    }
    // On the side panel's glass from macOS 26: no background of its own.
    .background { if !LiquidGlass.isAvailable { theme.background } }
    .accessibilityIdentifier("extension.sidePanel")
  }
}

/// The extension's icon and name at the left of the side card's toolbar band, before its buttons, while its side panel
/// shows: one line, cut off before the buttons in a narrow panel.
struct ExtensionSidePanelTitle: View {
  let system: ExtensionsSystem
  let extensionID: String

  var body: some View {
    HStack(spacing: 6) {
      ExtensionPopupIcon(system: system, id: extensionID, size: 16)
      Text(system.model.info(extensionID)?.name ?? "")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(.leading, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("extension.sidePanel.title")
    .e2eFrame("extension.sidePanel.title")
  }
}

/// Extension icon for popup headers (fallback `puzzlepiece.extension.fill` in the accent colour).
struct ExtensionPopupIcon: View {
  @Environment(Palette.self) private var palette: Palette?
  let system: ExtensionsSystem
  let id: String
  let size: CGFloat

  var body: some View {
    if let icon = system.icon(id) {
      Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
    } else {
      Image(systemName: "puzzlepiece.extension.fill")
        .font(.system(size: size, weight: .semibold))
        .foregroundColor(CommandTheme(palette).accent)
    }
  }
}

/// "Install <name>" (old inline `ModalView` for Web Store installs, skinny 350).
struct ExtensionInstallPromptView: View {
  let system: ExtensionsSystem
  let name: String
  let icon: IconSpec

  var body: some View {
    let workspace = system.workspaceLabel(system.currentWorkspaceID)
    ModalDialogView(
      title: "Install \(name)", icon: icon, text: "This will install the extension from the Chrome Web Store.",
      buttons: [
        ModalButton(title: workspace.map { "Only add to \($0)" } ?? "Add to this workspace", style: .mainAction) { [system] in
          system.answerInstall(system.currentWorkspaceID.map { .workspace($0) } ?? .global)
        },
        ModalButton(title: "Add to all workspaces", style: .secondaryAction) { [system] in system.answerInstall(.global) },
        ModalButton(title: "Cancel", style: .cancelAction) { [system] in system.answerInstall(nil) },
      ])
  }
}

/// The site permission prompts' layout (`ContentModalCard` with its list right under the sentence, `PermissionRowsView`),
/// for an extension's: its own icon as the header, and a row per permission in Chrome's words.
enum ExtensionPromptLayout {
  /// The extension's icon (the engine's, saved, or the install prompt's); the puzzle piece without one.
  @MainActor static func icon(_ system: ExtensionsSystem, _ id: String?) -> ContentModalIcon {
    id.flatMap { system.icon($0) }.map { .image($0) } ?? .icon("puzzlepiece.extension.fill")
  }

  /// A row per permission, with a symbol for what it reaches (Chrome's English messages; others get the puzzle piece).
  static func rows(_ permissions: [String]) -> [PromptCopy.Row] {
    permissions.map { PromptCopy.Row(icon: symbol(for: $0), label: $0) }
  }

  static func symbol(for permission: String) -> String {
    let p = permission.lowercased()
    if p.contains("website") || p.contains("site") { return "globe" }
    if p.contains("history") { return "clock.arrow.circlepath" }
    if p.contains("bookmark") { return "bookmark" }
    if p.contains("download") { return "arrow.down.circle" }
    if p.contains("clipboard") { return "doc.on.clipboard" }
    if p.contains("tab") { return "rectangle.on.rectangle" }
    if p.contains("notification") { return "bell" }
    if p.contains("location") { return "location" }
    if p.contains("communicate") || p.contains("native") { return "app.connected.to.app.below.fill" }
    return "puzzlepiece.extension"
  }
}

/// An extension Chrome turned off until the new permissions its update asks for are accepted (Chrome's "permissions
/// increase"; its bubble and re-enable dialog never show in Dew). "Allow and turn on" grants them through Chrome's own
/// re-enable path, its confirmation answered by the engine.
struct ExtensionPermissionsPromptView: View {
  let system: ExtensionsSystem
  let extensionID: String

  var body: some View {
    let info = system.model.info(extensionID)
    let name = info?.name ?? "This extension"
    let permissions = info?.newPermissions ?? []
    let buttons = [
      ContentModalButton(title: "Allow and turn on", role: .mainAction) { [system] in system.answerNewPermissions(extensionID, allow: true) },
      ContentModalButton(title: "Remove \(name)", role: .secondaryAction) { [system] in
        system.answerNewPermissions(extensionID, allow: false, remove: true)
      },
      ContentModalButton(title: "Not now", role: .cancelAction) { [system] in system.answerNewPermissions(extensionID, allow: false) },
    ]
    ContentModalCard(title: "\(name) is off", icon: ExtensionPromptLayout.icon(system, extensionID),
                     text: permissions.isEmpty ? "Its update asks for new permissions." : "Its update asks to:", buttons: buttons,
                     contentSpacing: permissions.isEmpty ? nil : 12) {
      if !permissions.isEmpty {
        PermissionRowsView(rows: ExtensionPromptLayout.rows(permissions), remember: nil)
          .e2eFrame("extension.permissionsPrompt.list")
      }
    }
    .modalKeyHandling(buttons)
    .e2eFrame("extension.permissionsPrompt.\(extensionID)")
  }
}

/// An extension asked for something Chrome confirms with its own dialog (kept off screen, answered from here):
/// `chrome.permissions.request` ("<name> asks for more" — Allow / Deny) or removing itself ("Remove <name>?" — Keep it /
/// Remove).
struct ExtensionRequestPromptView: View {
  let system: ExtensionsSystem
  let request: any ExtensionPromptRequest

  var body: some View {
    let name = request.extensionID.flatMap { system.model.info($0)?.name } ?? request.extensionName
    let permissions = request.kind == .permissions
    // Dew's own install's prompt: "Don't allow" is the no, and takes no Esc (Esc closes it with no answer).
    let explicitNo = request is any UnansweredPromptHandling
    let buttons = permissions ? [
      ContentModalButton(title: "Allow", role: .mainAction) { [system] in system.answerExtensionPrompt(allow: true) },
      ContentModalButton(title: explicitNo ? "Don't allow" : "Deny", role: .cancelAction, shortcutEnabled: !explicitNo) { [system] in
        system.answerExtensionPrompt(allow: false)
      },
    ] : [
      // Keeping it is the default (⏎ / Esc); removing takes a click.
      ContentModalButton(title: "Keep it", role: .mainAction) { [system] in system.answerExtensionPrompt(allow: false) },
      ContentModalButton(title: "Remove", role: .mildDanger, shortcutEnabled: false) { [system] in system.answerExtensionPrompt(allow: true) },
    ]
    let icon = request.iconFile.flatMap { NSImage(contentsOf: $0) }.map(ContentModalIcon.image) ?? ExtensionPromptLayout.icon(system, request.extensionID)
    ContentModalCard(title: permissions ? "\(name) asks for more" : "Remove \(name)?", icon: icon,
                     text: request.message ?? (permissions ? (request.lines.isEmpty ? "It asks for new permissions." : "It asks to:")
                                                           : "It's removed from every workspace."),
                     buttons: buttons, contentSpacing: request.lines.isEmpty ? nil : 12) {
      if !request.lines.isEmpty {
        PermissionRowsView(rows: permissions ? ExtensionPromptLayout.rows(request.lines)
                                             : request.lines.map { PromptCopy.Row(icon: "puzzlepiece.extension", label: $0) },
                           remember: nil)
      }
    }
    .modalKeyHandling(buttons)
    .e2eFrame("extension.requestPrompt")
  }
}
