import AppKit
import DewCore
import SwiftUI

/// The main content card: the displayed page (browser view, error page, new-page gradient or mini-window
/// placeholder) clipped to the rounded card (concentric with the window's corners, 1 pt inset), 1 pt primary@5 %
/// outline, typing ring; `RootView` draws the cards' levitation shadow under it (`shadowCard`). While the top bar shows,
/// the card's top is the toolbar band the URL row sits on.
struct PaneCard: View {
  enum Pane { case main, side }
  let pane: Pane
  /// `ShellGeometry.mainCard` / `sideCard`.
  let card: CGRect
  /// `ShellGeometry.toolbarBand`.
  let band: CGFloat
  let content: CGRect
  let cornerRadius: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let tab = pane == .main ? app.displayedPrimaryTab : app.displayedSecondaryTab
    // Behind a Peek the card is cut back by a gutter on every side as it opens (2026-10-28), on the Peek's spring.
    // Only its edges go: the page stays where it is, at its size (a scale moved its content around).
    let peekInset = ModalLayer.peekShown(app) ? ShellGeometry.margin : 0
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    let clip = card.insetBy(dx: inset, dy: inset)
    // The content frame in the clip's coordinates, shrunk by the outline inset on each side: exactly the clip when the
    // page doesn't extend under a floating top bar (it was 1 pt left / up of it, which left a 1 pt blank
    // strip on the right and bottom edges).
    let contentInClip = CGRect(x: content.minX - clip.minX + inset, y: content.minY - clip.minY + inset,
                               width: content.width - 2 * inset, height: content.height - 2 * inset)
    // The page sits 1 pt inside the card's outline: concentric with it (radius − inset), same curve as the window.
    let contentRadius = max(0, cornerRadius - inset)
    ZStack(alignment: .topLeading) {
      PaneContent(tab: tab, contentFrame: contentInClip, cornerRadius: contentRadius, containerSize: clip.size, topInset: band,
                  peekInset: peekInset,
                  agentLabelOnEdge: tab.flatMap { AgentEdgeLabel.room(for: $0.id, card: card, band: band) } != nil)
      if band > 0 {
        // The band: the page's top colour, so the bar and the page are one piece, with a faint divider along its bottom.
        // Drawn over the page: a revealed floating top bar covers the page's top rather than moving it. Clicks and window
        // drags go to the top bar laid over it.
        let tint = PaneToolbarTint(tab: tab, palette: palette)
        // A gradient runs from the page's left edge to its right, 1 pt inside the band's.
        let width = max(1, clip.width)
        ToolbarBandFill(tint: tint, start: contentInClip.minX / width, end: contentInClip.maxX / width)
          .id(tab?.id)  // another page in the pane: its look at once, like its controls (fades are within a page)
          .frame(width: max(0, clip.width), height: band)
          .overlay(alignment: .bottom) { if !tint.overBackdrop { ToolbarBandDivider(colorScheme: tint.colorScheme) } }
          .allowsHitTesting(false)
          .transition(.opacity)
      }
    }
    .frame(width: max(0, clip.width), height: max(0, clip.height), alignment: .topLeading)
    .animation(AnimationPolicy.app(PeekModalContainer.openSpring)) { content in
      content
        .clipShape(PeekCutBack(inset: peekInset, cornerRadius: contentRadius))
        .overlay {
          let typing = tab?.liveState.isEditableFocused == true && isFocusedPane(tab)
          RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
            .inset(by: typing ? 1 : 0.5)
            .stroke(typing ? palette.accent : Color.primary.opacity(0.05), lineWidth: typing ? 2 : 1)
            .shadow(color: typing ? palette.accent.opacity(0.12) : .clear, radius: 4)
            .padding(peekInset)
            .allowsHitTesting(false)
        }
        .background {
          // No shadow of its own: the cards' levitation shadow replaces the ported resting shadow (white 0.1 at 3 %, r3,
          // y1), which, cast by this 3 % fill, came out at about 0.1 %.
          RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
            .fill(Color(white: 0.1).opacity(0.03))
            .padding(peekInset)
        }
    }
    .offset(x: clip.minX, y: clip.minY)
  }

  /// The card as it casts the levitation shadow: its outline 1 pt inside `card`, covered up to the page's corner, which
  /// is concentric with the outline and so a touch sharper (the page is clipped to it on the outline's frame).
  static func shadowCard(card: CGRect, cornerRadius: CGFloat) -> CardLevitationShadow.Card {
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    return CardLevitationShadow.Card(rect: card.insetBy(dx: inset, dy: inset), cornerRadius: cornerRadius,
                                     coverRadius: max(0, cornerRadius - inset))
  }

  private func isFocusedPane(_ tab: BrowserTab?) -> Bool {
    guard let tab, let ws = tab.workspace else { return false }
    return (ws.liveState.focusedOn == .secondary) == tab.displayInSideView
  }
}

/// A card cut back by `inset` on every side, its corners kept (behind a Peek); animatable, so it closes in on the spring.
struct PeekCutBack: Shape {
  var inset: CGFloat
  let cornerRadius: CGFloat
  var animatableData: CGFloat {
    get { inset }
    set { inset = newValue }
  }
  func path(in rect: CGRect) -> Path {
    RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style).path(in: rect.insetBy(dx: inset, dy: inset))
  }
}

/// Split-screen / side-view card: a side page, or one of the side views (home, downloads, extensions…).
struct SidePaneCard: View {
  let card: CGRect
  let band: CGFloat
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
        .frame(width: max(0, card.width), height: max(0, card.height))
        .offset(x: card.minX, y: card.minY)
    } else {
      sideContent
    }
  }

  /// The side card as it casts the levitation shadow: a page card's (`PaneCard.shadowCard`), a side view's own frame, none
  /// for the drop target.
  @MainActor static func shadowCard(_ app: AppState, card: CGRect, cornerRadius: CGFloat) -> CardLevitationShadow.Card? {
    if app.rightPanel.showHover { return nil }
    if PaneToolbarTint.sideShowsPage(app) { return PaneCard.shadowCard(card: card, cornerRadius: cornerRadius) }
    return CardLevitationShadow.Card(rect: card, cornerRadius: cornerRadius)
  }

  @ViewBuilder
  private var sideContent: some View {
    if PaneToolbarTint.sideShowsPage(app) {
      PaneCard(pane: .side, card: card, band: band, content: content, cornerRadius: cornerRadius)
    } else {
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
      // The band above it is the view's own background.
      .padding(.top, band)
      .frame(width: max(0, card.width), height: max(0, card.height))
      // The Lazy Search glass from macOS 26 (2026-10-29); the views on it draw no background of their own there.
      .background { if LiquidGlass.isAvailable { PanelGlass(cornerRadius: cornerRadius) } else { palette.background } }
      .overlay(alignment: .top) {
        // In line with a page card's divider: its band starts inside the card's outline.
        if band > 0 {
          ToolbarBandDivider(colorScheme: nil)
            .frame(height: band + (cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0), alignment: .bottom)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style))
      .offset(x: card.minX, y: card.minY)
    }
  }
}

/// The toolbar band's look for a card (unified top bar): the page's own top colour, or the gradient along its top edge,
/// so the URL row and the page read as one piece, and the appearance the top bar's controls take on it. In incognito the
/// ink band (`InkGlass.band`): the band is Dew's chrome, which goes dark there, while the page keeps its colours.
struct PaneToolbarTint: Equatable {
  var color: Color
  /// Left to right across the band, instead of `color` (a page whose top is a smooth ramp, e.g. Slack's header).
  var gradient: Gradient?
  /// The page's look it was made from (nil: the frame or title-bar colour).
  var appearance: ToolbarAppearance?
  /// nil = the window's appearance.
  var colorScheme: ColorScheme?
  /// How the controls on the band are inked against its actual colours (`ToolbarInk`).
  var ink: ToolbarInk?
  /// New Page: the band is clear over the new-page gradient, which runs up under it, and has no divider.
  var overBackdrop = false

  /// A page card's band: the page's top (`TabLiveState.toolbarAppearance`). Before a new page's first colours: the
  /// pre-paint cover's colour (the title-bar colour); an error page or a mini-window placeholder: the frame colour
  /// they're drawn on; New Page (or no page): clear over its gradient, with controls for the gradient's lightness.
  @MainActor init(tab: BrowserTab?, palette: Palette) {
    if palette.incognito {
      self.init(color: palette.titleBar, colorScheme: .dark, palette: palette)
      return
    }
    if let live = tab?.liveState, tab?.isNewPage == false {
      if live.miniWindowID != nil || live.loadState.error != nil {
        self = .frame(palette)
        return
      }
      if let appearance = live.toolbarAppearance {
        let scheme: ColorScheme = appearance.prefersLightScheme ? .light : .dark
        switch appearance {
        case .solid(let rgba):
          self.init(color: Color(rgba: rgba), colorScheme: scheme)
          ink = ToolbarInk(backgrounds: [rgba], isDark: scheme == .dark)
        case .gradient(let stops):
          // Static stops in sRGB, mixed like the page's CSS gradient; the card's band spans the page's width.
          self.init(color: Color(rgba: appearance.color(at: 0.5)),
                    gradient: Gradient(stops: stops.map { .init(color: Color(rgba: $0.color), location: $0.location) }),
                    colorScheme: scheme)
          // Points along the whole ramp, as drawn: an accent can match a colour inside it, not only an end.
          ink = ToolbarInk(backgrounds: (0...8).map { appearance.color(at: Double($0) / 8) }, isDark: scheme == .dark)
        }
        self.appearance = appearance
        return
      }
    }
    if tab?.isNewPage ?? true {
      let look = NewPageBackgroundView.look(palette)
      self.init(color: .clear, colorScheme: look.prefersLightScheme ? .light : .dark)
      // Inked against the gradient along the band (its top edge, left to right, in a window-shaped box).
      let box = CGSize(width: 16, height: 10)
      ink = ToolbarInk(backgrounds: (0...8).map { look.color(at: CGPoint(x: Double($0) / 8 * box.width, y: 0), in: box) },
                       isDark: !look.prefersLightScheme)
      overBackdrop = true
      return
    }
    self.init(color: palette.titleBar, colorScheme: palette.titleBarColorScheme ?? palette.preferredColorScheme, palette: palette)
  }

  init(color: Color, gradient: Gradient? = nil, colorScheme: ColorScheme?) {
    self.color = color
    self.gradient = gradient
    self.colorScheme = colorScheme
  }

  /// A band of a palette colour (the title bar, the frame), its ink worked out from that colour in the band's appearance.
  @MainActor init(color: Color, colorScheme: ColorScheme?, palette: Palette) {
    self.init(color: color, colorScheme: colorScheme)
    let scheme = colorScheme ?? palette.resolvedColorScheme
    if let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua) {
      ink = ToolbarInk(backgrounds: [color.srgbRGBA(for: appearance)], isDark: scheme == .dark)
    }
  }

  /// The band's fill; a gradient runs from `start` to `end` (fractions of the band's width) and carries its end colours on.
  @ViewBuilder func fill(from start: CGFloat = 0, to end: CGFloat = 1) -> some View {
    if let gradient {
      LinearGradient(gradient: gradient, startPoint: UnitPoint(x: start, y: 0.5), endPoint: UnitPoint(x: end, y: 0.5))
    } else {
      color
    }
  }

  /// A card drawn on the frame colour (side views, error page, mini-window placeholder).
  @MainActor static func frame(_ palette: Palette) -> PaneToolbarTint {
    PaneToolbarTint(color: palette.background, colorScheme: palette.preferredColorScheme, palette: palette)
  }

  @MainActor static func main(_ app: AppState, palette: Palette) -> PaneToolbarTint {
    PaneToolbarTint(tab: app.displayedPrimaryTab, palette: palette)
  }

  @MainActor static func side(_ app: AppState, palette: Palette) -> PaneToolbarTint {
    sideShowsPage(app) ? PaneToolbarTint(tab: app.displayedSecondaryTab, palette: palette) : .frame(palette)
  }

  /// The side card shows a page (else a side view: home, downloads, extensions…).
  @MainActor static func sideShowsPage(_ app: AppState) -> Bool {
    app.rightPanel.sideViewType == .sideWebView && app.displayedSecondaryTab != nil
  }
}

/// A card's band fill. A new look fades in over the previous one (0.2 s), which stays opaque underneath, so the page never
/// shows through midway; Reduce Motion switches at once. Only the fill fades, and only within one appearance: the
/// controls' appearance switches at once, so a band turning from light to dark (or back) switches at once too.
/// Core Animation layers: the fade runs in the render server (a SwiftUI animation re-rendered the window's SwiftUI tree
/// every frame on the main thread, about 5 points of main-thread CPU in the Magic perf churn phases).
struct ToolbarBandFill: NSViewRepresentable {
  let tint: PaneToolbarTint
  let start: CGFloat
  let end: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeNSView(context: Context) -> ToolbarBandFillView { ToolbarBandFillView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ToolbarBandFillView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  func updateNSView(_ view: ToolbarBandFillView, context: Context) {
    view.show(ToolbarBandFillView.Look(tint: tint, start: start, end: end), fade: !reduceMotion)
  }
}

final class ToolbarBandFillView: NSView {
  struct Look: Equatable {
    var tint: PaneToolbarTint
    var start: CGFloat
    var end: CGFloat
  }

  static let fadeDuration: CFTimeInterval = 0.2
  private var look: Look?
  /// The visible look's layer (on top); layers under it are earlier looks still fading out from under it.
  private var top: CAGradientLayer?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for sublayer in layer?.sublayers ?? [] { sublayer.frame = bounds }
    CATransaction.commit()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // Frame and title-bar colours resolve per appearance.
    if let look, let top { configure(top, look) }
  }

  func show(_ new: Look, fade: Bool) {
    guard new != look, let host = layer else { return }
    let previous = look
    look = new
    let fill = CAGradientLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.frame = bounds
    configure(fill, new)
    host.addSublayer(fill)
    CATransaction.commit()
    top = fill
    // A new page in the pane, or only the gradient's span moved (a resize): at once. Also when the band turns from light to
    // dark or back, or its ink changes (`ToolbarInk.strong`): the controls on it change at once, and over the old fill
    // they'd be light on light (or dark on dark, or faint) for the whole fade.
    guard fade, let previous, previous.tint != new.tint, resolvedScheme(previous.tint) == resolvedScheme(new.tint),
          previous.tint.ink?.strong == new.tint.ink?.strong else {
      removeLayers(under: fill)
      return
    }
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self, weak fill] in
      guard let self, let fill, fill.superlayer != nil else { return }
      self.removeLayers(under: fill)
    }
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = 0
    animation.toValue = 1
    animation.duration = Self.fadeDuration
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    fill.add(animation, forKey: "fadeIn")
    CATransaction.commit()
  }

  /// The appearance the band's controls take (the window's when the tint sets none).
  private func resolvedScheme(_ tint: PaneToolbarTint) -> ColorScheme {
    tint.colorScheme ?? (ColorMath.isDark(effectiveAppearance) ? .dark : .light)
  }

  private func removeLayers(under fill: CALayer) {
    guard let sublayers = layer?.sublayers, let index = sublayers.firstIndex(of: fill) else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for below in sublayers[..<index] { below.removeFromSuperlayer() }
    CATransaction.commit()
  }

  private func configure(_ fill: CAGradientLayer, _ look: Look) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.startPoint = CGPoint(x: look.start, y: 0.5)
    fill.endPoint = CGPoint(x: look.end, y: 0.5)
    if let appearance = look.tint.appearance, case .gradient = appearance {
      // Sampled densely from the encoded-sRGB interpolation (the page's CSS one), whatever space Core Animation mixes in.
      let count = 33
      fill.colors = (0..<count).map { appearance.color(at: Double($0) / Double(count - 1)).cgColor }
      fill.locations = (0..<count).map { NSNumber(value: Double($0) / Double(count - 1)) }
    } else {
      var cg = CGColor(gray: 1, alpha: 1)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        cg = (NSColor(look.tint.color).usingColorSpace(.sRGB) ?? NSColor(look.tint.color)).cgColor
      }
      fill.colors = [cg, cg]
      fill.locations = nil
    }
    CATransaction.commit()
  }
}

private extension RGBA {
  var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

/// The faint line along the bottom of a card's toolbar band, in the band's appearance: one pixel of primary@5 %,
/// fainter than the `primary@8 %` hairline taken out on 09-29.
struct ToolbarBandDivider: View {
  /// The band's appearance (nil = the window's).
  let colorScheme: ColorScheme?
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    Rectangle()
      .fill(Color.primary.opacity(0.05))
      .frame(height: 1 / max(1, displayScale))
      .colorScheme(ifSet: colorScheme)
      .allowsHitTesting(false)
  }
}

extension View {
  /// Forces an appearance on the subtree; nil keeps the inherited one (the view's identity is kept either way).
  func colorScheme(ifSet scheme: ColorScheme?) -> some View {
    transformEnvironment(\.colorScheme) { if let scheme { $0 = scheme } }
  }

  /// Controls on a card's toolbar band: the band's appearance and ink (`ToolbarInk`). nil: off the band (on the frame),
  /// the window's appearance and no band ink.
  func toolbarBand(_ tint: PaneToolbarTint?) -> some View {
    colorScheme(ifSet: tint?.colorScheme).environment(\.toolbarInk, tint?.ink)
  }
}

/// What a pane shows for a tab.
struct PaneContent: View {
  let tab: BrowserTab?
  let contentFrame: CGRect
  let cornerRadius: CGFloat
  /// Final size of the pane's clip (`contentFrame` is relative to it); nil = the content fills it.
  var containerSize: CGSize?
  /// The card's toolbar band: the views drawn here (all but the page) start below it.
  var topInset: CGFloat = 0
  /// Behind a Peek, how far the card is cut back (`PaneCard`): SwiftUI's clip doesn't reach the page's own view.
  var peekInset: CGFloat = 0
  /// An agent's marker label is on the card's edge (`AgentEdgeLabels`), not over the page.
  var agentLabelOnEdge = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    page
  }

  @ViewBuilder
  private var page: some View {
    if let tab, !tab.isNewPage {
      if tab.liveState.miniWindowID != nil || tab.liveState.inFullscreenWindow {
        PoppedOutPlaceholderView(tab: tab)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.top, topInset)
          .background(palette.background)
      } else if let error = tab.liveState.loadState.error {
        ErrorPageView(tab: tab, error: error)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.top, topInset)
          .background(palette.background)
      } else {
        ZStack(alignment: .top) {
          BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: contentFrame, cornerRadius: cornerRadius, containerSize: containerSize,
                          cutBack: peekInset, browserGeneration: tab.liveState.browserGeneration)
          if let passwords = app.passwords {
            // Suggestions under the focused login field (page coordinates → the page view's frame, top-left).
            passwords.suggestionsOverlay(tabID: tab.id)
              .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
              .offset(x: contentFrame.minX, y: contentFrame.minY)
          }
          if !tab.liveState.startedFirstLoad {
            palette.titleBar.allowsHitTesting(false)
          }
          // Freed to save memory and coming back: its last picture until the live page has painted. Under the cards
          // below: a slow page's or a stuck or crashed page's card always shows over it.
          PageComebackOverlay(tab: tab, contentFrame: contentFrame)
          // "Still waiting for <host>…" once a navigation has committed nothing for 20 s (SlowPageOverlay.swift). Not while
          // the page is stuck or crashed: that card says what's wrong (its toast goes with the view, back after).
          if tab.liveState.trouble == nil {
            SlowPageOverlay(tab: tab, topInset: topInset).id(tab.id)
          }
          // Stuck or crashed: only this page frosts over, with its card.
          PageTroubleOverlay(tab: tab, contentFrame: contentFrame, topInset: topInset)
          if tab.liveState.isFinding {
            FindBarView(tab: tab).padding(.top, topInset).transition(.move(edge: .top))
          }
          // The agent's pointer and the box round what it's about to act on, over the page view's frame (not in the page).
          AgentCursorOverlay(tab: tab)
            .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
            .offset(x: contentFrame.minX, y: contentFrame.minY)
          // An agent acting on the page, or asking the person something on it (`dew`):
          // its label where the card's edge has no room, and its question. (Its glow is over the top bar: `AgentEdgeGlows`.)
          AgentPageOverlay(tab: tab, topInset: topInset, labelOnEdge: agentLabelOnEdge)
          if app.preferences.showLinksOnHover, let link = tab.liveState.hoveredLinkURL {
            PageLinkPreview(link: link, page: tab.url, isPrivate: app.runtime.isPrivate(tab))
              .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
              .offset(x: contentFrame.minX, y: contentFrame.minY)
          }
        }
      }
    } else if palette.incognito {
      IncognitoNewPageView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, topInset)
    } else {
      // Up under the toolbar band, which is clear over it (`PaneToolbarTint.overBackdrop`).
      NewPageBackgroundView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

/// Embeds the tab's `BrowserHandle.view`. The browser view is framed at the pane's CONTENT frame (which may
/// extend under a floating top bar) while this container is the clipped hole.
struct BrowserHostView: NSViewRepresentable {
  let tab: BrowserTab
  let runtime: TabRuntime
  let contentFrame: CGRect
  let cornerRadius: CGFloat
  /// The container's final size (`contentFrame` is relative to it); nil = `contentFrame` fills the container.
  var containerSize: CGSize?
  /// The mini-window's host: the only one that shows a popped-out page (the main pane never re-claims it).
  var isMiniWindow = false
  /// The HTML fullscreen window's host: the only one that shows its page while it is there.
  var isFullscreenWindow = false
  /// Behind a Peek: the page cut back by this on every side (`BrowserContainerView.cutBack`).
  var cutBack: CGFloat = 0
  /// `TabLiveState.browserGeneration`: a new browser for the tab (crash reload, workspace profile change) updates the
  /// host even when nothing else about the page changed.
  var browserGeneration = 0

  final class Coordinator {
    var updateGeneration = 0
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> BrowserContainerView {
    BrowserContainerView()
  }

  func updateNSView(_ view: BrowserContainerView, context: Context) {
    updateBrowser(in: view, coordinator: context.coordinator, animated: context.transaction.animation != nil)
  }

  /// - Parameter animated: SwiftUI animates this update (the container's frame changes over the next frames).
  func updateBrowser(in view: BrowserContainerView, coordinator: Coordinator, animated: Bool = false) {
    coordinator.updateGeneration &+= 1
    let generation = coordinator.updateGeneration
    view.layer?.cornerRadius = cornerRadius
    view.cutBack(by: cutBack, cornerRadius: cornerRadius)
    // Ownership: a page in its fullscreen window belongs to that window's host, a popped-out page to its mini-window's
    // host, otherwise to the main pane. The other hosts release it (never re-claim), whichever SwiftUI updates first.
    guard !tab.liveState.pendingDeletion, Self.owns(tab, isMiniWindow: isMiniWindow, isFullscreenWindow: isFullscreenWindow) else {
      view.show(nil, frame: contentFrame)
      return
    }
    if let browser = runtime.browser(for: tab) {
      view.show(browser.view, frame: contentFrame, containerSize: containerSize, animated: animated)
    } else {
      // Creating a browser mutates observable state; never do it inside a view update.
      view.show(nil, frame: contentFrame)
      let runtime = self.runtime, tab = self.tab, frame = contentFrame, containerSize = self.containerSize
      let isMiniWindow = self.isMiniWindow, isFullscreenWindow = self.isFullscreenWindow
      DispatchQueue.main.async { [weak view] in
        MainActor.assumeIsolated {
          // A later update (or dismantle) owns the container now. Check before creating or attaching any browser.
          guard let view, coordinator.updateGeneration == generation,
                !tab.liveState.pendingDeletion, Self.owns(tab, isMiniWindow: isMiniWindow, isFullscreenWindow: isFullscreenWindow),
                let b = runtime.ensureBrowser(for: tab) else { return }
          view.show(b.view, frame: frame, containerSize: containerSize)
        }
      }
    }
  }

  private static func owns(_ tab: BrowserTab, isMiniWindow: Bool, isFullscreenWindow: Bool) -> Bool {
    if tab.liveState.inFullscreenWindow { return isFullscreenWindow }
    return !isFullscreenWindow && (tab.liveState.miniWindowID != nil) == isMiniWindow
  }

  static func dismantleNSView(_ view: BrowserContainerView, coordinator: Coordinator) {
    coordinator.updateGeneration &+= 1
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

  /// The page's edges relative to this container's edges (negative = past them: under a floating top bar).
  /// Kept relative so the page follows the container through SwiftUI's animations: SwiftUI animates this view's frame
  /// every display frame but calls `show` once, and a page framed for the final layout sat at its end size inside a
  /// still-moving container (leaving focus mode flickered the right side, shrank the page, then resized it).
  private var pageInsets = NSEdgeInsets()
  /// The container's size in the layout `show` was given (where an animation of its frame ends).
  private var targetSize: CGSize?
  /// The page's size while the container moves: resizing a Chromium page holds the window's frames until the page has
  /// drawn at the new size, so a page resized on every animation frame froze sidebar / focus mode / split animations
  /// (~0.28 s on real pages) and halved live resize's frame rate. While the container animates the page keeps
  /// the larger of its size and its end size and only the clip moves: no
  /// blank strip, one resize at each end. Through a live resize it grows ahead of the window and follows it at most
  /// every `liveResizeInterval`.
  private var heldSize: CGSize?
  private var lastResize: TimeInterval = 0
  private var attachedFresh = false
  /// The last `show` came with an animation: a direct change (a divider step) needs no hold.
  private var holdsThroughAnimation = false
  private var settleTimer: Timer?
  static let liveResizeInterval: TimeInterval = 0.1
  /// How far ahead of the window the page grows during a live resize (points).
  static let liveResizeSlack: CGFloat = 120

  /// - Parameters:
  ///   - frame: the page's frame for the container's final size.
  ///   - containerSize: that final size (defaults to the frame filling the container).
  ///   - animated: SwiftUI animates the container to that size (the page is held meanwhile); else the page just fits.
  func show(_ browserView: NSView?, frame: CGRect, containerSize: CGSize? = nil, animated: Bool = false) {
    for sub in subviews where sub !== browserView { sub.removeFromSuperview() }
    guard let browserView else { return }
    if browserView.superview !== self {
      browserView.removeFromSuperview()
      addSubview(browserView)
      // Its frame is from where it was before (another pane, a mini-window): not a size to keep.
      heldSize = nil
      attachedFresh = true
    }
    browserView.autoresizingMask = []
    let container = containerSize ?? CGSize(width: frame.maxX, height: frame.maxY)
    pageInsets = NSEdgeInsets(top: frame.minY, left: frame.minX, bottom: container.height - frame.maxY, right: container.width - frame.maxX)
    // A re-show with the same target mid-animation (the browser created a turn later, an observation re-run) isn't the
    // end of the animation: it keeps the hold.
    if animated || targetSize != container { holdsThroughAnimation = animated }
    targetSize = container
    placePage()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placePage()
    if let mask = layer?.mask, cutBackInset > 0 { placeCutBack(mask) }
  }

  /// How far the page is cut back behind a Peek, on every side (a mask): it stays where it is, at its size.
  private var cutBackInset: CGFloat = 0

  /// Cuts the page back by `inset` on every side on the Peek's spring (`PeekSpring`), or brings its edges back (0).
  func cutBack(by inset: CGFloat, cornerRadius: CGFloat) {
    guard inset != cutBackInset, let layer else { return }
    let from = layer.mask?.presentation()?.bounds.size
      ?? CGSize(width: bounds.width - 2 * cutBackInset, height: bounds.height - 2 * cutBackInset)
    cutBackInset = inset
    let mask = layer.mask ?? CALayer()
    mask.backgroundColor = NSColor.black.cgColor
    mask.cornerRadius = cornerRadius
    mask.cornerCurve = WindowCorners.layerCurve
    placeCutBack(mask)
    layer.mask = mask
    guard AnimationPolicy.app.enabled else {
      if inset == 0 { layer.mask = nil }
      return
    }
    let spring = PeekSpring.animation("bounds", from: NSValue(rect: CGRect(origin: .zero, size: from)), to: NSValue(rect: mask.bounds))
    mask.add(spring, forKey: "dew.peek.cutBack")
    guard inset == 0 else { return }
    // Its edges back: the container's own corners clip it again, and a later resize isn't held to the mask.
    Task { @MainActor [weak self, weak mask] in
      try? await Task.sleep(for: .seconds(spring.duration))
      if let self, self.cutBackInset == 0, let layer = self.layer, layer.mask === mask { layer.mask = nil }
    }
  }

  private func placeCutBack(_ mask: CALayer) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    mask.frame = bounds.insetBy(dx: cutBackInset, dy: cutBackInset)
    CATransaction.commit()
  }

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    placePage()
  }

  private func pageSize(in container: CGSize) -> CGSize {
    CGSize(width: max(0, container.width - pageInsets.left - pageInsets.right),
           height: max(0, container.height - pageInsets.top - pageInsets.bottom))
  }

  /// Frames the page from the container's current bounds (flipped: y from the top).
  private func placePage(settled: Bool = false) {
    guard let page = subviews.first else { return }
    // A spring's last frames wobble within half a point of its end: the page fits the end (each sub-point refit was a
    // page resize, several per sidebar toggle).
    let atTarget = targetSize.map { abs($0.width - bounds.width) < 0.5 && abs($0.height - bounds.height) < 0.5 } ?? true
    let wobble = !settled && holdsThroughAnimation && !inLiveResize && targetSize != nil && atTarget
    let exact = pageSize(in: bounds.size)
    let fit = wobble ? pageSize(in: targetSize ?? bounds.size) : exact
    let current = attachedFresh ? fit : page.frame.size
    attachedFresh = false
    var size = fit
    if !settled, inLiveResize {
      let held = heldSize ?? current
      let ahead = CGSize(width: fit.width + Self.liveResizeSlack, height: fit.height + Self.liveResizeSlack)
      let recent = ProcessInfo.processInfo.systemUptime - lastResize < Self.liveResizeInterval
      if fit.width > held.width || fit.height > held.height {
        // The window outgrew it (the card would show a strip it doesn't cover): at once, ahead of the window both ways.
        size = CGSize(width: max(held.width, ahead.width), height: max(held.height, ahead.height))
      } else if recent || held.width - fit.width <= 2 * Self.liveResizeSlack && held.height - fit.height <= 2 * Self.liveResizeSlack {
        size = held
      } else {
        // Well past the shrinking window: it follows, still ahead of it (a step back needs no resize).
        size = ahead
      }
    } else if !settled, !atTarget, holdsThroughAnimation {
      let end = targetSize.map { pageSize(in: $0) } ?? fit
      let held = heldSize ?? current
      size = CGSize(width: max(held.width, end.width, fit.width), height: max(held.height, end.height, fit.height))
    }
    // Sized to the end while the card is a fraction of a point off it: fitted exactly once the card stands still.
    if size == exact {
      heldSize = nil
      settleTimer?.invalidate()
      settleTimer = nil
    } else {
      heldSize = size
      // An animation's last frame can stop short of the layout's size (rounding) and a live resize can pause: the page
      // fits once its container has stood still (0.4 s, a live resize 0.6 s: a busy Mac's frames and steps come slower).
      settleTimer?.invalidate()
      let timer = Timer(timeInterval: inLiveResize ? 0.6 : 0.4, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated { self?.placePage(settled: true) }
      }
      RunLoop.main.add(timer, forMode: .common)   // live resize runs the event-tracking mode
      settleTimer = timer
    }
    let frame = CGRect(origin: CGPoint(x: pageInsets.left, y: pageInsets.top), size: size)
    if page.frame != frame {
      if page.frame.size != size { lastResize = ProcessInfo.processInfo.systemUptime }
      page.frame = frame
    }
  }

  func hideAll() {
    for sub in subviews { sub.removeFromSuperview() }
  }
}

/// Preferences › Advanced "Preview URL": the hovered link's destination over the page's bottom-left corner, on the
/// right while the pointer is in that corner; the site's icon once loaded (not on a private page: Google's favicon
/// service would get the link's site); ⌘ / ⇧ name where it opens. The Lazy Search glass from macOS 26
/// (2026-10-29).
struct PageLinkPreview: View {
  let link: URL
  let page: URL?
  var isPrivate = false
  @Environment(AppState.self) private var app

  var body: some View {
    GeometryReader { geo in
      let frame = geo.frame(in: .global)
      LinkPreviewBubble(link: link, page: page, modifiers: app.commandSystem?.env.keyboard.currentModifiers ?? [],
                        icon: isPrivate ? nil : FaviconURL.forPage(link).flatMap { app.commandSystem?.imageCache.image(for: $0) },
                        movesRight: LinkPreview.movesRight(pointer: pointer(in: frame), in: frame.size),
                        surface: LiquidGlass.isAvailable ? AnyView(PanelGlass(cornerRadius: 6)) : nil)
        .glassPanelShadow(else: .base)  // before macOS 26 the bubble's own
    }
  }

  /// The pointer in the page's coordinates (the root hosting view fills the window, top-left origin).
  private func pointer(in frame: CGRect) -> CGPoint? {
    guard let window = app.mainWindow, let content = window.contentView else { return nil }
    let location = window.mouseLocationOutsideOfEventStream
    return CGPoint(x: location.x - frame.minX, y: content.bounds.height - location.y - frame.minY)
  }
}
