import AppKit
import DewCore
import SwiftUI

/// The main content card: the displayed page (browser view, error page, new-page wallpaper or mini-window
/// placeholder) clipped to the rounded hole (concentric with the window's corners, 1 pt inset), 1 pt primary@5 %
/// outline, typing ring.
struct PaneCard: View {
  enum Pane { case main, side }
  let pane: Pane
  let hole: CGRect
  let content: CGRect
  let cornerRadius: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let tab = pane == .main ? app.displayedPrimaryTab : app.displayedSecondaryTab
    let inset: CGFloat = cornerRadius > 0 ? 1 : 0
    let clip = hole.insetBy(dx: inset, dy: inset)
    let contentInClip = CGRect(x: content.minX - clip.minX, y: content.minY - clip.minY, width: content.width - 2 * inset, height: content.height - 2 * inset)
    // The page sits 1 pt inside the card's outline: concentric with it (radius − inset), same curve as the window.
    let contentRadius = max(0, cornerRadius - inset)
    ZStack(alignment: .topLeading) {
      PaneContent(tab: tab, contentFrame: contentInClip, cornerRadius: contentRadius)
    }
    .frame(width: max(0, clip.width), height: max(0, clip.height), alignment: .topLeading)
    .clipShape(RoundedRectangle(cornerRadius: contentRadius, style: WindowCorners.style))
    .overlay {
      let typing = tab?.liveState.isEditableFocused == true && isFocusedPane(tab)
      RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
        .inset(by: typing ? 1 : 0.5)
        .stroke(typing ? palette.accent : Color.primary.opacity(0.05), lineWidth: typing ? 2 : 1)
        .shadow(color: typing ? palette.accent.opacity(0.12) : .clear, radius: 4)
        .allowsHitTesting(false)
    }
    .background {
      RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
        .fill(Color(white: 0.1).opacity(0.03))
        .shadow(color: Color(white: 0.1).opacity(0.03), radius: 3, y: 1)
    }
    .offset(x: clip.minX, y: clip.minY)
  }

  private func isFocusedPane(_ tab: BrowserTab?) -> Bool {
    guard let tab, let ws = tab.workspace else { return false }
    return (ws.liveState.focusedOn == .secondary) == tab.displayInSideView
  }
}

/// Split-screen / side-view card: a side page, or one of the side views (home, downloads, extensions…).
struct SidePaneCard: View {
  let hole: CGRect
  let content: CGRect
  let cornerRadius: CGFloat
  let isOverlay: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    if isOverlay {
      // Hover mode (a main page dragged while the panel was closed): the side content is hidden
      // and only the drop target shows, blurring the main card under it (0.2 s fade — run
      // by Core Animation in `SplitScreenDropTargetOverlay`).
      SplitScreenDropTargetOverlay(cornerRadius: cornerRadius)
        .frame(width: max(0, hole.width), height: max(0, hole.height))
        .offset(x: hole.minX, y: hole.minY)
    } else {
      sideContent
    }
  }

  @ViewBuilder
  private var sideContent: some View {
    switch app.rightPanel.sideViewType {
    case .sideWebView where app.displayedSecondaryTab != nil:
      PaneCard(pane: .side, hole: hole, content: content, cornerRadius: cornerRadius)
    default:
      ZStack {
        switch app.rightPanel.sideViewType {
        case .downloadManager: DownloadsSideView()
        case .extensions: ExtensionsSideSlot(showsPopup: false)
        case .modal(.extensionPopup): ExtensionsSideSlot(showsPopup: true)
        case .cheatSheet:
          if let commands = app.commandSystem { commands.cheatSheetView() } else { SplitScreenHomeView() }
        default: SplitScreenHomeView()
        }
      }
      .frame(width: max(0, hole.width), height: max(0, hole.height))
      .background(palette.background)
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style))
      .offset(x: hole.minX, y: hole.minY)
    }
  }
}

/// What a pane shows for a tab.
struct PaneContent: View {
  let tab: BrowserTab?
  let contentFrame: CGRect
  let cornerRadius: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    if let tab, !tab.isNewPage {
      if tab.liveState.miniWindowID != nil {
        PoppedOutPlaceholderView(tab: tab)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(palette.background)
      } else if let error = tab.liveState.loadState.error {
        ErrorPageView(tab: tab, error: error)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(palette.background)
      } else {
        ZStack(alignment: .top) {
          BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: contentFrame, cornerRadius: cornerRadius)
          if let passwords = app.passwords {
            // Suggestions under the focused login field (page coordinates → the page view's frame, top-left).
            passwords.suggestionsOverlay(tabID: tab.id)
              .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
              .offset(x: contentFrame.minX, y: contentFrame.minY)
          }
          if !tab.liveState.startedFirstLoad {
            palette.titleBar.allowsHitTesting(false)
          }
          if tab.liveState.isFinding {
            FindBarView(tab: tab).transition(.move(edge: .top))
          }
        }
      }
    } else {
      NewPageBackgroundView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

/// Embeds the tab's `BrowserHandle.view`. The browser view is framed at the pane's CONTENT frame (which may
/// extend under a floating sidebar/top bar) while this container is the clipped hole.
struct BrowserHostView: NSViewRepresentable {
  let tab: BrowserTab
  let runtime: TabRuntime
  let contentFrame: CGRect
  let cornerRadius: CGFloat
  /// The mini-window's host: the only one that shows a popped-out page (the main pane never re-claims it).
  var isMiniWindow = false

  func makeNSView(context: Context) -> BrowserContainerView {
    BrowserContainerView()
  }

  func updateNSView(_ view: BrowserContainerView, context: Context) {
    view.layer?.cornerRadius = cornerRadius
    // Ownership: a popped-out page belongs to its mini-window's host, otherwise to the main pane. The other host
    // releases it (never re-claims), whichever of the two SwiftUI updates first.
    guard (tab.liveState.miniWindowID != nil) == isMiniWindow else {
      view.show(nil, frame: contentFrame)
      return
    }
    if let browser = runtime.browser(for: tab) {
      view.show(browser.view, frame: contentFrame)
    } else {
      // Creating a browser mutates observable state; never do it inside a view update.
      view.show(nil, frame: contentFrame)
      let runtime = self.runtime, tab = self.tab, frame = contentFrame
      let isMiniWindow = self.isMiniWindow
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let b = runtime.ensureBrowser(for: tab), (tab.liveState.miniWindowID != nil) == isMiniWindow else { return }
          view.show(b.view, frame: frame)
        }
      }
    }
  }

  static func dismantleNSView(_ view: BrowserContainerView, coordinator: ()) {
    view.hideAll()
  }

  /// Fills the offer; never measure the browser subtree through Auto Layout.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: BrowserContainerView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// Clip container for browser views (layer-clipped so Chromium's compositor layers are rounded too). Holds exactly the
/// browser being shown: other pages are removed from the container (never hidden via `isHidden` — the engine owns
/// visibility through `setVisible`, and a view outside any window lets Chromium throttle it).
final class BrowserContainerView: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = WindowCorners.layerCurve
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func show(_ browserView: NSView?, frame: CGRect) {
    for sub in subviews where sub !== browserView { sub.removeFromSuperview() }
    guard let browserView else { return }
    if browserView.superview !== self {
      browserView.removeFromSuperview()
      addSubview(browserView)
    }
    browserView.autoresizingMask = []
    if browserView.frame != frame { browserView.frame = frame }
  }

  func hideAll() {
    for sub in subviews { sub.removeFromSuperview() }
  }
}
