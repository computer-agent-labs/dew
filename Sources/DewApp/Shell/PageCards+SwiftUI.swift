import AppKit
import DewCore
import SwiftUI

// Today's app's side of the page cards (PageCards.swift): the layer a pane puts over its page, and the SwiftUI view that
// draws a page's cards. The AppKit app has its own (PageCards+Twin.swift).

extension PageCards {
  /// The view that draws `tabID`'s cards (`PageCardsRoot`), made with its first card, outside any SwiftUI update.
  static func makeHost(tabID: UUID, presenter: ModalPresenter) -> NSView {
    let host = NSHostingView(rootView: PageCardsRoot(tabID: tabID, presenter: presenter, app: nil, style: .pane, inBrowserWindow: true,
                                                     keysBlocked: false))
    host.sizingOptions = []
    host.safeAreaRegions = []
    return host
  }

  /// `host` (from `makeHost`) as the layer showing it now has it: its window, its place's style, whether its keys are free.
  static func update(_ host: NSView, app: AppState, style: PageCardStyle, inBrowserWindow: Bool, keysBlocked: Bool) {
    guard let host = host as? NSHostingView<PageCardsRoot> else { return }
    let root = host.rootView
    if root.app !== app || root.style != style || root.inBrowserWindow != inBrowserWindow || root.keysBlocked != keysBlocked {
      host.rootView = PageCardsRoot(tabID: root.tabID, presenter: root.presenter, app: app, style: style, inBrowserWindow: inBrowserWindow,
                                    keysBlocked: keysBlocked)
    }
  }

  /// The width `tabID`'s top card takes where nothing narrows it, for the side panel's grow (the AppKit app's measures its
  /// widened card): nil here, its own width (`AppState.fitSideCard`).
  static func shownCardWidth(tabID: UUID, app: AppState) -> CGFloat? { nil }

  /// The point (in the window) is on `tabID`'s top card, not its dim (`PageCardsLayerView`'s answer guard). nil: not
  /// laid out yet (a frame read for another card, or none).
  static func cardContains(tabID: UUID, windowPoint: NSPoint) -> Bool? {
    guard let host = host(for: tabID), let drawn = cardFrames[tabID], !drawn.frame.isEmpty,
          drawn.id == existingPresenter(for: tabID)?.current?.id else { return nil }
    return drawn.frame.contains(host.convert(windowPoint, from: nil))
  }
}

/// The card layer of a page's place (a pane, a mini-window's page, HTML full screen): the top of it, taking clicks and
/// hover only while the page shown has a card up, then over the whole page.
struct PageCardsLayer: NSViewRepresentable {
  let tabID: UUID?
  /// The page's place's corners: the dim stays inside them.
  var cornerRadius: CGFloat = 0
  var style: PageCardStyle = .pane
  /// Something of the place's own is over the page's card (a mini-window's Peek or "Open subpage?", a command modal
  /// shown there): the card doesn't take Return or Esc.
  var keysBlocked = false
  @Environment(AppState.self) private var app

  func makeNSView(context: Context) -> PageCardsLayerView { PageCardsLayerView() }

  func updateNSView(_ view: PageCardsLayerView, context: Context) {
    view.layer?.cornerRadius = cornerRadius
    view.show(tabID, app: app, style: style, keysBlocked: keysBlocked)
  }

  static func dismantleNSView(_ view: PageCardsLayerView, coordinator: ()) { view.show(nil, app: nil, style: .pane, keysBlocked: false) }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PageCardsLayerView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// What a page's card layer draws: the page dimmed (only the page) and its top card, as the window's modal layer drew
/// them over the window, sized to the page's place. Its keys (Return, Esc) are the focused page's alone: in split view
/// the other page's card waits for a click on it.
struct PageCardsRoot: View {
  typealias Style = PageCardStyle

  let tabID: UUID
  let presenter: ModalPresenter
  let app: AppState?
  let style: Style
  /// Shown in a browser window's pane (else a mini-window's or full screen's page, the only one there).
  let inBrowserWindow: Bool
  /// Something of the place's own is over the card (`PageCardsLayer.keysBlocked`).
  let keysBlocked: Bool

  /// The layer's own coordinates (its host's: the stack fills it), where the card's frame is read (`PageCards.cardFrames`).
  private static let space = "pageCardsRoot"

  var body: some View {
    if let app {
      GeometryReader { proxy in
        if let modal = presenter.current {
          let fit = laidOut(proxy.size, app: app)
          ZStack {
            backdrop
              .contentShape(Rectangle())
              // Pointer action: backdrop-click
              .onTapGesture { ModalLayer.backdropTapped(modal, in: presenter, app: app) }
            PresentedModalView(modal: modal, presenter: presenter, popupSize: popupSize(in: fit),
                               popupLimit: popupLimit(in: fit))
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { PageCards.cardFrames[tabID] = (modal.id, $0) }
          }
          .frame(width: proxy.size.width, height: proxy.size.height)
          .coordinateSpace(.named(Self.space))
          .environment(\.modalCardRoom, style == .pane ? PageCards.paneCardWidth(in: fit.width) : proxy.size.width - 40)
          .transition(.opacity)
        }
      }
      .environment(\.modalTakesKeys, PageCards.takesKeys(app, tabID: tabID, inBrowserWindow: inBrowserWindow, keysBlocked: keysBlocked))
      .environment(\.colorScheme, app.palette.resolvedColorScheme)
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .ignoresSafeArea()
    }
  }

  @ViewBuilder
  private var backdrop: some View {
    switch style {
    case .pane: Color(white: 0.6).opacity(0.3).blendMode(.luminosity)
    case .miniWindow: Color.black.opacity(0.1)
    }
  }

  /// The place's size where its motion ends (a pane's width as laid out, `BrowserContainerView.layoutPageSize`), when
  /// that's wider than now: the right panel growing for this card is a spring, and a card fitted to each of its frames
  /// resized a pop-up's page on every one (8–10 times a grow) and wrapped a question's text again on each.
  private func laidOut(_ size: CGSize, app: AppState) -> CGSize {
    guard style == .pane, let tab = app.library.tab(withID: tabID),
          let container = app.runtime.browser(for: tab)?.view.superview as? BrowserContainerView else { return size }
    return CGSize(width: max(size.width, container.layoutPageSize.width), height: size.height)
  }

  /// The most a pop-up's card can take: in a pane, `paneCardWidth`; in a mini-window, as over the window
  /// (`PresentedModalView.popupLimit`).
  private func popupLimit(in size: CGSize) -> CGSize {
    let limit = PresentedModalView.popupLimit(in: size)
    guard style == .pane else { return limit }
    return CGSize(width: PageCards.paneCardWidth(in: size.width), height: limit.height)
  }

  /// The standard pop-up card, made smaller to fit a small page (a side pane, a mini-window).
  private func popupSize(in size: CGSize) -> CGSize {
    let limit = popupLimit(in: size)
    return CGSize(width: min(Metrics.popupModalSize.width, limit.width), height: min(Metrics.popupModalSize.height, limit.height))
  }

}

extension EnvironmentValues {
  /// A card's Return and Esc are taken (`modalKeyHandling`): false for a page's card that isn't the focused page's.
  @Entry var modalTakesKeys = true
}
