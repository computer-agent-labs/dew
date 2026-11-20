import AppKit
import DewCore
import SwiftUI

/// The main content card: the displayed page (browser view, error page, new-page gradient or mini-window
/// placeholder) clipped to the rounded card (concentric with the window's corners, 1 pt inset), 1 pt primary@5 %
/// outline, the typing halo under it (`TypingLook`; the held typing ring with `DEW_TYPING_LOOK=ring`); `RootView` draws
/// the cards' levitation shadow under it (`shadowCard`). While the top bar shows,
/// the card's top is the toolbar band the URL row sits on.
struct PaneCard: View {
  enum Pane { case main, side }
  let pane: Pane
  /// Where the side card is in its host (`SideCardHost`): the main card reports its edge to it.
  @Environment(SideCardMotion.self) private var sideMotion: SideCardMotion?
  /// `ShellGeometry.mainCard` / `sideCard`.
  let card: CGRect
  /// `ShellGeometry.toolbarBand`.
  let band: CGFloat
  let content: CGRect
  let cornerRadius: CGFloat
  /// The other card in split screen (the same space as `card`): the typing halo is cut out over it, so it never falls on
  /// the other page (as `RootView`'s levitation shadow is).
  var neighbour: CGRect? = nil
  /// A Peek is up, as the side card's host is told it (`SideCardPlace`); nil reads it here (the main card, in the root).
  var peekShown: Bool? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let tab = pane == .main ? app.displayedPrimaryTab : app.displayedSecondaryTab
    // Behind a Peek the card is cut back by a gutter on every side as it opens (2026-10-28), on the Peek's spring.
    // Only its edges go: the page stays where it is, at its size (a scale moved its content around).
    let peekInset = peekShown ?? ModalLayer.peekShown(app) ? ShellGeometry.margin : 0
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    let (clip, contentInClip) = ShellGeometry.cardClip(card: card, content: content, inset: inset)
    // The page sits 1 pt inside the card's outline: concentric with it (radius − inset), same curve as the window.
    let contentRadius = max(0, cornerRadius - inset)
    // The held typing ring only with `DEW_TYPING_LOOK=ring` (`TypingLook`): by default the card's body doesn't read the
    // focus at all (a focus change runs only `PaneTypingHalo`), and its outline stays at rest.
    let typing = TypingLook.current == .ring && Self.showsTyping(tab, app)
    // Behind a Peek its edges close in on the Peek's spring, each part run by Core Animation (the same
    // look and motion, "AppKit for the animation, so it is more optimized"): SwiftUI animating one clip over the whole
    // card, the page's view in it, cost about 300 ms of dropped frames per Peek on a real profile. The page's own
    // view (`BrowserContainerView.cutBack`), the band (`ToolbarBandFillView.cutBack`) and the faint fill and outline
    // (`PeekCardEdges`) each have a mask or layer on the same spring; only the SwiftUI drawn over the page (find bar,
    // overlays) or instead of it (new page, error page) is still clipped by SwiftUI, in `PaneContent`.
    ZStack(alignment: .topLeading) {
      // The typing halo: one soft glow out from under the card as typing starts, below everything in it (`TypingLook`).
      if TypingLook.current == .halo {
        PaneTypingHalo(tab: tab, cornerRadius: cornerRadius, inset: peekInset,
                       avoid: neighbour.map { $0.offsetBy(dx: -clip.minX, dy: -clip.minY) })
          .frame(width: max(0, clip.width), height: max(0, clip.height))
      }
      // No shadow of its own: the cards' levitation shadow replaces the ported resting shadow (white 0.1 at 3 %, r3, y1),
      // which, cast by this 3 % fill, came out at about 0.1 %.
      // The main card's fill reports its right edge as SwiftUI moves it: the side card slides beside it (`SideCardHost`).
      // Also draws the resting 1 pt outline 1 pt outside `clip` (the card's outline ring) behind `PaneContent` and
      // `ToolbarBandFill` so both stay aligned to `clip` (0 pt apart on every sidebar frame) while the front `.outline`
      // layer stays hidden at rest, letting WindowServer promote Chromium's `CALayerHost` to a hardware plane.
      let restOutline = Color.primary.opacity(0.05)
      let outlineActive = typing || peekInset > 0
      PeekCardEdges(role: .fill, color: Color(white: 0.1).opacity(0.03), cornerRadius: cornerRadius, inset: peekInset,
                    edgeReport: pane == .main ? sideMotion : nil, borderColor: restOutline,
                    borderWidth: outlineActive ? 0 : 1, borderOutset: inset)
        .frame(width: max(0, clip.width), height: max(0, clip.height))
      PaneContent(tab: tab, contentFrame: contentInClip, cornerRadius: contentRadius, containerSize: clip.size, topInset: band,
                  peekInset: peekInset,
                  // Only with an agent's mark or Dew Agent's notice on the page: `room` reads the title's gap, which moves
                  // on every frame the title does (a sidebar slide), and the card would run its body again each frame
                  // for nothing.
                  agentLabelOnEdge: tab.flatMap {
                    AgentPresence.shared.marks[$0.id] == nil && AgentPresence.shared.questions[$0.id]?.isNotice != true
                      ? nil : AgentEdgeLabel.room(for: $0.id, card: card, band: band)
                  } != nil,
                  isMainPane: pane == .main, isSidePane: pane == .side)
      // The band: the page's top colour, so the bar and the page are one piece, with a faint divider along its bottom.
      // Drawn over the page: a revealed floating top bar covers the page's top rather than moving it. Clicks and window
      // drags go to the top bar laid over it.
      // Always part of the card, `band` tall (0 without a bar): entering or leaving focus mode it closes or opens with the
      // page's top edge, which moves with it (`PageTopProbe`), its divider riding that edge, as wide as the card on every
      // frame. It used to be put in or taken out with a fade: gone at once entering (the page jumped up into a hole),
      // and leaving laid out at its end width while the card still moved, its divider and corner dragging after it
      // (2026-11-10; shell-perf).
      let tint = PaneToolbarTint(tab: tab, palette: palette)
      // A gradient runs from the page's left edge to its right, 1 pt inside the band's.
      let width = max(1, clip.width)
      ToolbarBandFill(tint: tint, start: contentInClip.minX / width, end: contentInClip.maxX / width,
                      divider: !tint.overBackdrop, cutBack: peekInset, cornerRadius: contentRadius, paneSize: clip.size,
                      pageID: tab?.id)
        .modifier(PixelHeight(height: band, width: max(0, clip.width)))
        .allowsHitTesting(false)
      PeekCardEdges(role: .outline, color: typing ? palette.accent : restOutline, lineWidth: typing ? 2 : 1,
                    glow: typing ? palette.accent.opacity(0.12) : .clear, cornerRadius: cornerRadius, inset: peekInset,
                    restingHidden: !outlineActive)
        .frame(width: max(0, clip.width), height: max(0, clip.height))
    }
    .frame(width: max(0, clip.width), height: max(0, clip.height), alignment: .topLeading)
    .offset(x: clip.minX, y: clip.minY)
  }

  /// The card as it casts the levitation shadow: its outline 1 pt inside `card`, covered up to the page's corner, which
  /// is concentric with the outline and so a touch sharper (the page is clipped to it on the outline's frame).
  static func shadowCard(card: CGRect, cornerRadius: CGFloat) -> CardLevitationShadow.Card {
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    return CardLevitationShadow.Card(rect: card.insetWithin(dx: inset, dy: inset), cornerRadius: cornerRadius,
                                     coverRadius: max(0, cornerRadius - inset))
  }

  /// A field in `tab` is being typed in and its pane is the focused one; not in Classic with single keys off
  /// (`CommandSettings.showsTypingIndicator`). Read in this order, the look's own setting and pane first.
  @MainActor static func showsTyping(_ tab: BrowserTab?, _ app: AppState) -> Bool {
    app.showsTypingIndicator && isFocusedPane(tab) && tab?.liveState.displaysEditableFocused == true
  }

  @MainActor static func isFocusedPane(_ tab: BrowserTab?) -> Bool {
    guard let tab, let ws = tab.workspace else { return false }
    return (ws.liveState.focusedOn == .secondary) == tab.displayInSideView
  }
}

/// The default typing look (`TypingLook.halo`): its own small view, so a focus change runs only this body, not the card's.
struct PaneTypingHalo: View {
  let tab: BrowserTab?
  let cornerRadius: CGFloat
  let inset: CGFloat
  /// The other card, in this card's space (`PaneCard.neighbour`).
  let avoid: CGRect?
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    TypingHaloLayer(tabID: tab?.id, shows: app.showsTypingIndicator && PaneCard.isFocusedPane(tab),
                    fieldFocused: tab?.liveState.displaysEditableFocused == true, color: palette.accent,
                    look: TypingHaloLook.look(for: palette.resolvedColorScheme),
                    cornerRadius: cornerRadius, inset: inset, avoid: avoid)
  }
}

struct TypingHaloLayer: NSViewRepresentable {
  let tabID: UUID?
  let shows: Bool
  let fieldFocused: Bool
  let color: Color
  let look: TypingHaloLook
  let cornerRadius: CGFloat
  let inset: CGFloat
  let avoid: CGRect?

  func makeNSView(context: Context) -> TypingHaloView { TypingHaloView() }

  func updateNSView(_ view: TypingHaloView, context: Context) {
    view.update(tabID: tabID, shows: shows, fieldFocused: fieldFocused, color: color.resolve(in: context.environment).cgColor,
                look: look, cornerRadius: cornerRadius, inset: inset, avoid: avoid)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: TypingHaloView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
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

/// A page card's faint fill (`.fill`, under the page) or its outline and typing glow (`.outline`, over it), drawn by
/// Core Animation so that behind a Peek it closes in with the card on the Peek's spring (`PeekCutBackMask`) without
/// SwiftUI re-rendering per frame. The outline is `RoundedRectangle(cornerRadius:).inset(by: lineWidth / 2)
/// .stroke(lineWidth:)` on the card `inset` in: a border that wide; its glow is cast by the border alone. A change of
/// colour, width or glow (typing starts or stops) eases over on the same spring, as SwiftUI's did.
struct PeekCardEdges: NSViewRepresentable {
  enum Role { case fill, outline }
  let role: Role
  let color: Color
  var lineWidth: CGFloat = 0
  var glow: Color = .clear
  let cornerRadius: CGFloat
  let inset: CGFloat
  /// The main card's fill: its right edge, each time it moves, for the side card's slide (`SideCardMotion.mainCardEdge`).
  var edgeReport: SideCardMotion? = nil
  /// Optional resting border drawn on the background `.fill` layer (visible in the 1 pt ring around the page).
  var borderColor: Color? = nil
  var borderWidth: CGFloat = 0
  /// How far `.fill`'s resting border extends outside `bounds` (1 pt when the view is framed to `clip` rather than `card`).
  var borderOutset: CGFloat = 0
  /// When true on `.outline`, hides the front view once no typing/Peek animation is active so WindowServer can promote
  /// Chromium's `CALayerHost` to a hardware overlay plane at 120 Hz.
  var restingHidden: Bool = false

  func makeNSView(context: Context) -> PeekCardEdgesView { PeekCardEdgesView() }

  func updateNSView(_ view: PeekCardEdgesView, context: Context) {
    view.edgeReport = edgeReport
    let environment = context.environment
    view.show(PeekCardEdgesView.Look(filled: role == .fill, color: color.resolve(in: environment).cgColor, lineWidth: lineWidth,
                                     glow: glow.resolve(in: environment).cgColor, cornerRadius: cornerRadius,
                                     fillBorderColor: borderColor?.resolve(in: environment).cgColor,
                                     fillBorderWidth: borderWidth, fillBorderOutset: borderOutset),
              inset: inset, restingHidden: role == .outline && restingHidden)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PeekCardEdgesView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// Split-screen / side-view card: a side page, or one of the side views (home, downloads, extensions…).
struct SidePaneCard: View {
  let card: CGRect
  let band: CGFloat
  let content: CGRect
  let cornerRadius: CGFloat
  let isOverlay: Bool
  /// The main card: the side page's typing halo is cut out over it (`PaneCard.neighbour`).
  var neighbour: CGRect? = nil
  /// The closed cheat sheet kept in the window (`SideCardHost`), at the place it opens at: not drawn, no clicks; its
  /// kept sheet out of the accessibility tree from the close's first frame and its hosting view hidden after a moment
  /// (`KeptCheatSheetSlotView.hideDelay`).
  /// Opening it shows the same views again, which no longer leave and join the window at every close and open: with an
  /// assistive app running (an AX client: VoiceOver, window managers, launchers, password managers), SwiftUI updates its
  /// accessibility focus for each hosting view joining the window.
  var parked = false
  /// A Peek is up (`PaneCard.peekShown`): given by the side card's host.
  var peekShown: Bool? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  /// The side card's slide (in its host, `SideCardHost`): while it closes, the card draws what it showed as the close began.
  @Environment(SideCardMotion.self) private var motion: SideCardMotion?

  /// `DEW_PANEL_VIEWS_REATTACH=1`: a closed cheat sheet's card leaves the window, as before (its kept sheet's hosting view
  /// taken out of the window, put back at the next opening).
  static let reattaches = ProcessInfo.processInfo.environment["DEW_PANEL_VIEWS_REATTACH"] == "1"

  /// The side view stays in the window while closed: the kept cheat sheet (`KeptCheatSheet`; not with
  /// `DEW_RIGHT_PANEL_OPEN_OLD=1`, which makes a new one each time). Not the other side views (a page, downloads, Dew Agent,
  /// extensions: they read live state or start work as they appear).
  @MainActor static func keepsClosed(_ app: AppState) -> Bool {
    !reattaches && !RightPanelOpen.old && app.rightPanel.sideViewType == .cheatSheet && app.commandSystem != nil
  }

  var body: some View {
    Group {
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
    // Kept, closing or opening: everything in it at its place at once; opening, only its opacity moves, as the fade a new
    // card came in with (`.opacity` insertion).
    .animation(nil, value: parked)
    .opacity(parked ? 0 : 1)
    // Closing, at once (a removed card went in one frame, no fade: measured frame by frame);
    // a fade here made the close show up to ~10-30 ms later.
    .transaction(value: parked) { if parked { $0.animation = nil } }
    .allowsHitTesting(!parked)
    // Not `.accessibilityHidden(parked)`: flipping it made SwiftUI redo the card's accessibility in the close's turn (an
    // assistive app running); the slot hides its sheet from VoiceOver itself, and the rest of the card has no element.
  }

  /// The side card as it casts the levitation shadow: a page card's (`PaneCard.shadowCard`), a side view's own frame, none
  /// for the drop target.
  @MainActor static func shadowCard(_ app: AppState, card: CGRect, cornerRadius: CGFloat) -> CardLevitationShadow.Card? {
    if app.rightPanel.showHover { return nil }
    if PaneToolbarTint.sideShowsPage(app) { return PaneCard.shadowCard(card: card, cornerRadius: cornerRadius) }
    return CardLevitationShadow.Card(rect: card, cornerRadius: cornerRadius)
  }

  /// What the card draws. While it closes (the panel's state closed, or its slide out under way, and not opened again),
  /// what it last drew open, whatever has changed underneath: a docked popup's close makes the panel Extensions for
  /// next time, but the card slides out as the popup, its page in it, never an empty box or the manager. Gone past the
  /// edge it isn't drawn, and the next opening shows what's there then; opened again mid-slide, what's there now. The
  /// kept cheat sheet, parked, draws what's there.
  private var drawn: SideCardDrawn {
    let now = SideCardDrawn(showsPage: PaneToolbarTint.sideShowsPage(app), type: app.rightPanel.sideViewType)
    guard let motion, !parked else { return now }
    if motion.present, motion.leaving || !app.rightPanel.isShowingOrOpening, let held = motion.drawn { return held }
    motion.drawn = now
    return now
  }

  @ViewBuilder
  private var sideContent: some View {
    let drawn = drawn
    if drawn.showsPage {
      PaneCard(pane: .side, card: card, band: band, content: content, cornerRadius: cornerRadius, neighbour: neighbour,
               peekShown: peekShown)
    } else {
      ZStack {
        switch drawn.type {
        case .downloadManager: DownloadsSideView()
        case .extensions: ExtensionsSideSlot(showsPopup: false)
        case .modal(.extensionPopup): ExtensionsSideSlot(showsPopup: true)
        case .modal(.extensionSidePanel(let id)):
          if let extensions = app.extensions { extensions.sidePanelView(id) } else { SplitScreenHomeView() }
        case .cheatSheet:
          // Kept built after its first showing (`KeptCheatSheet`); `DEW_RIGHT_PANEL_OPEN_OLD=1`: a new one each time.
          if let commands = app.commandSystem {
            if RightPanelOpen.old { commands.cheatSheetView() } else { KeptCheatSheetSlot(app: app, commands: commands, parked: parked) }
          } else {
            SplitScreenHomeView()
          }
        default: SplitScreenHomeView()
        }
      }
      // The band above it is the view's own background.
      .padding(.top, band)
      .frame(width: max(0, card.width), height: max(0, card.height))
      // The Lazy Search glass from macOS 26 (2026-10-29); the views on it draw no background of their own there.
      .background { if LiquidGlass.isAvailable { PanelGlass(cornerRadius: cornerRadius) } else { palette.background } }
      .overlay(alignment: .top) {
        // In line with a page card's divider: its band starts inside the card's outline. Always there, at the band's
        // edge as it opens or closes (no fade), cut off with it.
        ToolbarBandDivider(colorScheme: nil)
          .frame(maxHeight: .infinity, alignment: .bottom)
          .modifier(PixelHeight(height: band > 0.5 ? band + (cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0) : 0, width: nil))
          .clipped()
      }
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style))
      .offset(x: card.minX, y: card.minY)
    }
  }
}

/// `RootView`'s box: the cheat sheet has been shown in this window (not observed: only the body sets it, as it shows).
@MainActor
final class KeptSidePanel {
  var kept = false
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

  /// `color` as AppKit's (the band's Core Animation fill, `ToolbarBandFillView`).
  var nsColor: NSColor { NSColor(color) }

  /// A page card's band: the page's top (`TabLiveState.toolbarAppearance`). Before a new page's first colours: the
  /// pre-paint cover's colour (the title-bar colour); an error page or a mini-window placeholder: the frame colour
  /// they're drawn on; New Page (or no page): clear over its gradient, with controls for the gradient's lightness.
  @MainActor init(tab: BrowserTab?, palette: Palette) {
    if palette.incognito {
      self.init(color: palette.titleBar, colorScheme: .dark, palette: palette)
      return
    }
    if tab?.dewPage == .findTheRaccoon {
      // The game's page: the band is its night sky, so the bar and the game are one piece.
      self.init(color: RaccoonGame.night, colorScheme: .dark)
      ink = ToolbarInk(backgrounds: [RaccoonGame.nightRGBA], isDark: true)
      return
    }
    if let live = tab?.liveState, tab?.isNativePage == false {
      if live.miniWindowID != nil || live.loadError != nil {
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
    if tab?.isNativePage ?? true {
      let look = NewPageBackgroundView.look(palette)
      self.init(color: .clear, colorScheme: look.prefersLightScheme ? .light : .dark)
      // Inked against what is under the band: the gradient's top edge, or the picture's dots there (`topBand`).
      ink = ToolbarInk(backgrounds: look.topBand, isDark: !look.prefersLightScheme)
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
/// controls' appearance switches at once, so a band turning from light to dark (or back) switches at once too. A change
/// no one can see (`ToolbarBandFade`: within ΔE76 2, as a busy page's resampled top mostly is) takes the new colour at
/// once on the layer shown, or is left as drawn under one 8-bit step: no crossfade layer for it.
/// Core Animation layers: the fade runs in the render server (a SwiftUI animation re-rendered the window's SwiftUI tree
/// every frame on the main thread, about 5 points of main-thread CPU in the Magic perf churn phases).
struct ToolbarBandFill: NSViewRepresentable {
  let tint: PaneToolbarTint
  let start: CGFloat
  let end: CGFloat
  /// The faint divider along its bottom (`ToolbarBandDivider`'s look), drawn here so the Peek's cut-back mask clips it.
  var divider = false
  /// Behind a Peek: the card cut back by this on every side (`ToolbarBandFillView.cutBack`), its corners `cornerRadius`,
  /// on the pane `paneSize` big (the band is its top).
  var cutBack: CGFloat = 0
  var cornerRadius: CGFloat = 0
  var paneSize: CGSize = .zero
  /// The page it's the band of: another page's look comes at once (fades are within a page). Passed in, not an `.id`:
  /// a new view had no earlier frame, and with a page attached mid-motion it stood at its end while the card slid
  ///.
  var pageID: UUID?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeNSView(context: Context) -> ToolbarBandFillView { ToolbarBandFillView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ToolbarBandFillView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  func updateNSView(_ view: ToolbarBandFillView, context: Context) {
    let samePage = view.pageID == pageID
    view.pageID = pageID
    view.show(ToolbarBandFillView.Look(tint: tint, start: start, end: end), fade: !reduceMotion && samePage)
    view.showDivider(divider ? ToolbarBandDivider.color(tint.colorScheme, in: context.environment) : nil,
                     scale: context.environment.displayScale)
    view.cutBack(by: cutBack, cornerRadius: cornerRadius, pane: paneSize)
  }
}


/// The faint line along the bottom of a card's toolbar band, in the band's appearance: one pixel of primary@5 %,
/// fainter than the `primary@8 %` hairline taken out on 09-29.
struct ToolbarBandDivider: View {
  /// The band's appearance (nil = the window's).
  let colorScheme: ColorScheme?

  /// Its colour in the band's appearance (`scheme`, nil = the inherited one), for the band's own layer.
  static func color(_ scheme: ColorScheme?, in environment: EnvironmentValues) -> CGColor {
    var environment = environment
    if let scheme { environment.colorScheme = scheme }
    return Color.primary.opacity(0.05).resolve(in: environment).cgColor
  }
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
  /// Behind a Peek, how far the card is cut back (`PaneCard`): what's drawn here is clipped to it on the Peek's spring,
  /// the page's own view by its mask (`BrowserContainerView.cutBack`).
  var peekInset: CGFloat = 0
  /// An agent's marker label is on the card's edge (`AgentEdgeLabels`), not over the page.
  var agentLabelOnEdge = false
  /// The window's main pane (registers its container for immediate browser attachment on tab switches).
  var isMainPane = false
  /// The window's side split pane (registers its container for self-tracked pointer hover bypass).
  var isSidePane = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  /// The page's container, for `PageTopProbe` to move the page with the animated top inset.
  @State private var pageTop = PageTopLink()

  var body: some View {
    page
    .overlay(alignment: .bottom) {
      // The log drawer of a server Dew runs for this local page's project; closing it
      // leaves the server running.
      if let tab { DevServerDrawerOverlay(tab: tab).peekCutBack(peekInset, cornerRadius: cornerRadius) }
    }
    .overlay {
      // A swipe chain under way: isolated so `PaneContent` doesn't subscribe to `presentationHold` or `Palette` on normal pages.
      PanePresentationCover(topInset: topInset)
    }
    .overlay {
      // The page's own cards (its pop-up, its questions, its alerts: `PageCards`), over everything drawn on the page, as
      // the window's modal layer was. Not for a page shown elsewhere (a mini-window, full screen: its cards are there).
      if let tab, tab.dewPage == nil, !tab.isNewPage, tab.liveState.miniWindowID == nil, !tab.liveState.inFullscreenWindow {
        PageCardsLayer(tabID: tab.id, cornerRadius: cornerRadius)
      }
    }
  }

  @ViewBuilder
  private var page: some View {
    if let tab, tab.dewPage == .findTheRaccoon {
      // Find the Raccoon: the whole page area under the top bar, on the game's own night sky (the band is that colour too).
      RaccoonGamePage(tab: tab)
        // A game of its own for each page, and for a page turned private: never another's web view, names or best score.
        .id(RaccoonGamePage.Identity(tab: tab.id, isPrivate: app.runtime.isPrivate(tab)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, topInset)
        .background(RaccoonGame.night)
        .peekCutBack(peekInset, cornerRadius: cornerRadius)
    } else if let tab, let dewPage = tab.dewPage {
      // Dew's own page, on New Page's gradient, drawn here (never loaded in the engine).
      ZStack {
        // A Dew Agent chat's tab: its words on frosted glass, not on the picture's dots (`NewPageFrost`).
        NewPageBackgroundView(frosted: dewPage == .agentThread)
        DewPageView(page: dewPage, tab: tab).padding(.top, topInset)
          .environment(\.overFrostedPicture, dewPage == .agentThread)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .peekCutBack(peekInset, cornerRadius: cornerRadius)
    } else if let tab, !tab.isNewPage {
      if tab.liveState.miniWindowID != nil || (tab.liveState.inFullscreenWindow && !tab.liveState.inEngineFullscreenWindow) {
        PoppedOutPlaceholderView(tab: tab)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.top, topInset)
          .background(palette.background)
          .peekCutBack(peekInset, cornerRadius: cornerRadius)
      } else if let error = tab.liveState.loadError {
        ErrorPageView(tab: tab, error: error)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.top, topInset)
          .background(palette.background)
          .peekCutBack(peekInset, cornerRadius: cornerRadius)
      } else {
        ZStack(alignment: .top) {
          BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: contentFrame, cornerRadius: cornerRadius, containerSize: containerSize,
                          cutBack: peekInset, browserGeneration: tab.liveState.browserGeneration, pageTop: pageTop,
                          mainPaneApp: isMainPane ? app : nil, sidePaneApp: isSidePane ? app : nil)
          // The page's top inset as SwiftUI animates it: the page moves with the band's edge on every frame.
          PageTopProbe(link: pageTop)
            .frame(width: 1, height: max(0, contentFrame.minY))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
          // Isolated overlay tree: link hovers, find bar, slow-page and agent state changes never re-evaluate `PaneContent`
          // or `BrowserHostView`, and `.peekCutBack` runs only when an overlay is actually drawn.
          PanePageOverlays(tab: tab, contentFrame: contentFrame, cornerRadius: cornerRadius, topInset: topInset,
                           peekInset: peekInset, agentLabelOnEdge: agentLabelOnEdge)
          // In the engine's own fullscreen window: the card over the engine's placeholder, as for the shell's window.
          if tab.liveState.inEngineFullscreenWindow {
            PoppedOutPlaceholderView(tab: tab)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .padding(.top, topInset)
              .background(palette.background)
              .peekCutBack(peekInset, cornerRadius: cornerRadius)
          }
        }
      }
    } else if palette.incognito {
      IncognitoNewPageView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, topInset)
        .peekCutBack(peekInset, cornerRadius: cornerRadius)
    } else {
      // Up under the toolbar band, which is clear over it (`PaneToolbarTint.overBackdrop`).
      NewPageBackgroundView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .peekCutBack(peekInset, cornerRadius: cornerRadius)
    }
  }
}

private struct PanePresentationCover: View {
  let topInset: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let hold = app.presentationHold
    PresentationCover(hold: hold, fades: app.presentationRevealFades,
                      fallback: hold != nil && hold?.cover == nil ? palette.background : .clear)
      .padding(.top, topInset)
  }
}

private struct PanePageOverlays: View {
  let tab: BrowserTab
  let contentFrame: CGRect
  let cornerRadius: CGFloat
  let topInset: CGFloat
  let peekInset: CGFloat
  let agentLabelOnEdge: Bool
  @State private var peekClipped = false
  @State private var lastPeekInset: CGFloat = 0
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  private var needsSlowPageOverlay: Bool {
    tab.liveState.trouble == nil && tab.liveState.currentSlowPage != nil
  }

  private var hasAnyOverlayForPeek: Bool {
    let presence = AgentPresence.shared
    if !tab.liveState.startedFirstLoad || tab.liveState.trouble != nil || tab.liveState.isFinding || tab.liveState.comeback != nil {
      return true
    }
    if needsSlowPageOverlay || tab.liveState.protectedVideoBar != nil { return true }
    if app.preferences.showLinksOnHover && tab.liveState.hoveredLinkURL != nil { return true }
    if app.passwords?.controller.suggestions[tab.id]?.visible == true { return true }
    if app.passwords?.autofill?.controller.suggestions[tab.id]?.visible == true { return true }
    if presence.marks[tab.id] != nil || presence.questions[tab.id] != nil || presence.cursors[tab.id] != nil { return true }
    if !presence.pointings(on: tab.id).isEmpty { return true }
    return false
  }

  var body: some View {
    let overlays = ZStack(alignment: .top) {
      if let passwords = app.passwords {
        // Suggestions under the focused login field (page coordinates → the page view's frame, top-left).
        passwords.suggestionsOverlay(tabID: tab.id)
          .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
          .offset(x: contentFrame.minX, y: contentFrame.minY)
        // Saved addresses under the focused address field.
        if let autofill = passwords.autofill {
          autofill.suggestionsOverlay(tabID: tab.id)
            .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
            .offset(x: contentFrame.minX, y: contentFrame.minY)
        }
      }
      if !tab.liveState.startedFirstLoad {
        palette.titleBar.allowsHitTesting(false)
      }
      // Freed to save memory and coming back: its last picture until the live page has painted. Under the cards
      // below: a slow page's or a stuck or crashed page's card always shows over it.
      PageComebackOverlay(tab: tab, contentFrame: contentFrame)
      // "Still waiting for <host>…" once a navigation has committed nothing for 20 s (SlowPageOverlay.swift). `TabRuntime`
      // owns the 20 s timer; mounted only once `currentSlowPage` is active so normal (< 20 s) navigations pay zero overlay
      // teardown/rebuild churn.
      if needsSlowPageOverlay {
        SlowPageOverlay(tab: tab, topInset: topInset).id(tab.id)
      }
      // "This video can't play in Dew" (WebKit routing's bar): the page's glass toast while it shows here.
      ProtectedVideoBarOverlay(tab: tab).id(tab.id)
      // Stuck or crashed: only this page frosts over, with its card.
      PageTroubleOverlay(tab: tab, contentFrame: contentFrame, topInset: topInset)
      // ⌘F: the bar slides in from under the band, as in a mini-window and a Peek (2026-11-25): clipped to the
      // page below the band, so it never shows over the band while it moves. Opening and closing slide
      // (`FindBarView.setShown`), not the pane showing another page with or without its bar.
      ZStack(alignment: .top) {
        if tab.liveState.isFinding {
          FindBarView(tab: tab).transition(.move(edge: .top))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .clipped()
      .padding(.top, topInset)
      // What an agent points out to the person (`dew point`), under its pointer, over the page view's frame.
      AgentPointOverlay(tab: tab, origin: contentFrame.origin)
        .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
        .offset(x: contentFrame.minX, y: contentFrame.minY)
      // The agent's pointer and the box round what it's about to act on, over the page view's frame (not in the page).
      AgentCursorOverlay(tab: tab)
        .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
        .offset(x: contentFrame.minX, y: contentFrame.minY)
      // An agent acting on the page, or asking the person something on it (`dew`):
      // its label where the card's edge has no room, and its question. (Its glow is over the top bar: `AgentEdgeGlows`.)
      AgentPageOverlay(tab: tab, topInset: topInset, labelOnEdge: agentLabelOnEdge, contentFrame: contentFrame)
      if app.preferences.showLinksOnHover, let link = tab.liveState.hoveredLinkURL {
        PageLinkPreview(link: link, page: tab.url, isPrivate: app.runtime.isPrivate(tab))
          .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
          .offset(x: contentFrame.minX, y: contentFrame.minY)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    // Where the agent's marker and a question's banner are, for what agents point out (`AgentPointOverlay`).
    .coordinateSpace(.named(AgentPointOverlay.cardSpace))

    // Short-circuit when `peekInset == 0` so idle pages avoid extra observation reads and run zero `PeekCutBack` ticks on Peek.
    // Latch `peekClipped` once clipped so exiting overlays stay clipped until Peek closes, and snap immediately without
    // springing inward if an overlay enters mid-Peek while `peekInset` is stationary.
    let needsClip = peekInset > 0 && (peekClipped || hasAnyOverlayForPeek)
    let activePeekInset = needsClip ? peekInset : 0
    let animatePeek = peekInset > 0 ? (lastPeekInset != peekInset) : peekClipped
    overlays
      .peekCutBack(activePeekInset, cornerRadius: cornerRadius, animated: animatePeek)
      .onAppear {
        lastPeekInset = peekInset
        if peekInset > 0 && hasAnyOverlayForPeek { peekClipped = true }
      }
      .onChange(of: needsClip) { _, clipped in
        if clipped { peekClipped = true }
      }
      .onChange(of: peekInset) { _, newValue in
        lastPeekInset = newValue
        if newValue == 0 { peekClipped = false }
      }
  }
}

private extension View {
  /// Cut back by `inset` on every side behind a Peek, its corners `cornerRadius`, closing in on the Peek's spring
  /// (`PeekCutBack`): what SwiftUI draws in a pane (the page's own view and the band are cut back by Core Animation).
  func peekCutBack(_ inset: CGFloat, cornerRadius: CGFloat, animated: Bool = true) -> some View {
    animation(animated ? AnimationPolicy.app(PeekModalContainer.openSpring) : nil) { content in
      content.clipShape(PeekCutBack(inset: inset, cornerRadius: cornerRadius))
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
  /// That mini-window's id: it shows the page only while it is the page's mini-window (one closing as the page pops out
  /// again, updated late by a change it still observes, would take the page back from the new one).
  var miniWindowID: UUID?
  /// The HTML fullscreen window's host: the only one that shows its page while it is there.
  var isFullscreenWindow = false
  /// Behind a Peek: the page cut back by this on every side (`BrowserContainerView.cutBack`).
  var cutBack: CGFloat = 0
  /// `TabLiveState.browserGeneration`: a new browser for the tab (crash reload, workspace profile change) updates the
  /// host even when nothing else about the page changed.
  var browserGeneration = 0
  /// Where `PageTopProbe` finds this container (nil: the page's top is set, not animated).
  var pageTop: PageTopLink?
  /// Non-nil for the main pane: registers this container on `AppState` for immediate browser attachment on tab switches.
  var mainPaneApp: AppState?
  /// Non-nil for the side pane: registers this container on `AppState` so root hover bypass knows where the live side page sits.
  var sidePaneApp: AppState? = nil

  struct LayoutSnapshot: Equatable {
    var autoHideTopBar: Bool
    var focusMode: Bool
    var showLeftPanel: Bool
    var leftPanelFloating: Bool
    var sidebarWidth: CGFloat?
    var rightPanelShowing: Bool
    var rightPanelHover: Bool
    var rightPanelWidth: CGFloat
    var splitScreenShowsSideTab: Bool
    var windowSize: CGSize

    @MainActor init(app: AppState, windowSize: CGSize) {
      autoHideTopBar = app.layout.autoHideTopBar
      focusMode = app.focus.focusMode
      showLeftPanel = app.layout.showLeftPanel
      leftPanelFloating = app.layout.leftPanelFloatingEnabled
      sidebarWidth = app.sidebar.liveResizeWidth
      rightPanelShowing = app.rightPanel.showing
      rightPanelHover = app.rightPanel.showHover
      rightPanelWidth = app.rightPanel.width
      splitScreenShowsSideTab = app.splitScreenShowsSideTab
      self.windowSize = windowSize
    }
  }

  final class Coordinator {
    var updateGeneration = 0
    weak var container: BrowserContainerView?
    weak var registeredApp: AppState?
    weak var registeredSideApp: AppState?
    var contentFrame: CGRect = .zero
    var containerSize: CGSize?
    var layoutSnapshot: LayoutSnapshot?
    var appliedCutBack: CGFloat = 0
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> BrowserContainerView {
    BrowserContainerView()
  }

  func updateNSView(_ view: BrowserContainerView, context: Context) {
    pageTop?.container = view
    view.topLink = pageTop
    let coordinator = context.coordinator
    coordinator.container = view
    coordinator.contentFrame = contentFrame
    coordinator.containerSize = containerSize
    if let app = mainPaneApp {
      if app.mainBrowserContainer !== view { app.mainBrowserContainer = view }
      if let window = view.window {
        coordinator.layoutSnapshot = LayoutSnapshot(app: app, windowSize: window.frame.size)
      }
    }
    if let app = sidePaneApp {
      if app.sideBrowserContainer !== view { app.sideBrowserContainer = view }
      coordinator.registeredSideApp = app
    }
    if let app = mainPaneApp, coordinator.registeredApp !== app {
      coordinator.registeredApp = app
      let runtime = self.runtime
      app.attachPrimaryBrowserImmediately = { [weak coordinator, weak runtime, weak app] tab in
        guard let coordinator, let app, let container = coordinator.container, let window = container.window,
              !coordinator.contentFrame.isEmpty,
              coordinator.appliedCutBack == 0, !ModalLayer.peekShown(app),
              let snapshot = coordinator.layoutSnapshot,
              snapshot == LayoutSnapshot(app: app, windowSize: window.frame.size),
              !tab.liveState.pendingDeletion, !tab.isNewPage, tab.dewPage == nil,
              tab.liveState.startedFirstLoad, !tab.liveState.isDiscarded, !tab.liveState.isCrashed,
              tab.liveState.trouble == nil, tab.liveState.comeback == nil,
              tab.liveState.miniWindowID == nil, !tab.liveState.inFullscreenWindow,
              tab.liveState.loadError == nil,
              let browser = runtime?.browser(for: tab) else { return }
        if browser.view.superview !== container { SwitchCost.count("pane.attach") }
        SwitchCost.measure("pane.show") {
          container.show(browser.view, frame: coordinator.contentFrame, containerSize: coordinator.containerSize, animated: false)
        }
      }
    }
    updateBrowser(in: view, coordinator: coordinator, animated: context.transaction.animation != nil)
  }

  /// - Parameter animated: SwiftUI animates this update (the container's frame changes over the next frames).
  func updateBrowser(in view: BrowserContainerView, coordinator: Coordinator, animated: Bool = false) {
    coordinator.updateGeneration &+= 1
    let generation = coordinator.updateGeneration
    view.layer?.cornerRadius = cornerRadius
    coordinator.appliedCutBack = cutBack
    view.cutBack(by: cutBack, cornerRadius: cornerRadius)
    // Ownership: a page in its fullscreen window belongs to that window's host, a popped-out page to its mini-window's
    // host, otherwise to the main pane. The other hosts release it (never re-claim), whichever SwiftUI updates first.
    guard !tab.liveState.pendingDeletion, Self.owns(tab, isMiniWindow: isMiniWindow, miniWindowID: miniWindowID, isFullscreenWindow: isFullscreenWindow) else {
      view.show(nil, frame: contentFrame)
      return
    }
    if let browser = runtime.browser(for: tab) {
      // While the page switches engine, the page it leaves stays until the new one's first document (`switchEngine`).
      let shown = runtime.shownView(for: tab) ?? browser.view
      if shown.superview !== view { SwitchCost.count("pane.attach") }
      SwitchCost.measure("pane.show") { view.show(shown, frame: contentFrame, containerSize: containerSize, animated: animated) }
    } else {
      // Creating a browser mutates observable state; never do it inside a view update.
      view.show(nil, frame: contentFrame)
      let runtime = self.runtime, tab = self.tab, frame = contentFrame, containerSize = self.containerSize
      let isMiniWindow = self.isMiniWindow, miniWindowID = self.miniWindowID, isFullscreenWindow = self.isFullscreenWindow
      DispatchQueue.main.async { [weak view] in
        MainActor.assumeIsolated {
          // A later update (or dismantle) owns the container now. Check before creating or attaching any browser.
          guard let view, coordinator.updateGeneration == generation,
                !tab.liveState.pendingDeletion, Self.owns(tab, isMiniWindow: isMiniWindow, miniWindowID: miniWindowID, isFullscreenWindow: isFullscreenWindow),
                let b = SwitchCost.measure("browser.create", { runtime.ensureBrowser(for: tab) }) else { return }
          LaunchMarks.mark("page.firstEngineView")
          // The probe may not have moved yet (an animated update's page still starts at its top.
          SwitchCost.measure("pane.show") { view.show(b.view, frame: frame, containerSize: containerSize, inAnimatedUpdate: animated) }
        }
      }
    }
  }

  private static func owns(_ tab: BrowserTab, isMiniWindow: Bool, miniWindowID: UUID?, isFullscreenWindow: Bool) -> Bool {
    // In the engine's own fullscreen window (WebKit's), the page's view stays where it was: the engine put its
    // placeholder there and gives the page back to it.
    if tab.liveState.inFullscreenWindow, !tab.liveState.inEngineFullscreenWindow { return isFullscreenWindow }
    if isMiniWindow, let miniWindowID { return !isFullscreenWindow && tab.liveState.miniWindowID == miniWindowID }
    return !isFullscreenWindow && (tab.liveState.miniWindowID != nil) == isMiniWindow
  }

  static func dismantleNSView(_ view: BrowserContainerView, coordinator: Coordinator) {
    coordinator.updateGeneration &+= 1
    if coordinator.container === view {
      if coordinator.registeredApp?.mainBrowserContainer === view {
        coordinator.registeredApp?.mainBrowserContainer = nil
      }
      if coordinator.registeredSideApp?.sideBrowserContainer === view {
        coordinator.registeredSideApp?.sideBrowserContainer = nil
      }
      coordinator.registeredApp?.attachPrimaryBrowserImmediately = nil
      coordinator.registeredApp = nil
      coordinator.registeredSideApp = nil
      coordinator.container = nil
    }
    view.hideAll()
  }

  /// Fills the offer; never measure the browser subtree through Auto Layout.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: BrowserContainerView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// As tall as the page's top inset: SwiftUI animates its frame with the card's, and each new height moves the page
/// (`BrowserContainerView.slidePageTop`); no SwiftUI update per frame.
struct PageTopProbe: NSViewRepresentable {
  let link: PageTopLink

  func makeNSView(context: Context) -> PageTopProbeView { PageTopProbeView() }
  func updateNSView(_ view: PageTopProbeView, context: Context) { view.link = link }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PageTopProbeView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// A height that SwiftUI animates, laid out in whole pixels: a band's divider between two pixel rows read darker
///. Rounded up, so the band reaches the page's top, which isn't rounded: rounded to the nearest pixel, in
/// full screen (the card's top moving by fractions there) a pixel row of the frame showed between them.
nonisolated struct PixelHeight: ViewModifier, Animatable {
  var height: CGFloat
  /// nil: as wide as offered.
  let width: CGFloat?
  @Environment(\.displayScale) private var scale

  var animatableData: CGFloat {
    get { height }
    set { height = newValue }
  }

  func body(content: Content) -> some View {
    // A hair under a whole pixel is that pixel: floating-point noise doesn't add one.
    content.frame(width: width, height: max(0, (height * scale - 0.01).rounded(.up) / scale))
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

/// The pane's cover while a swipe chain holds it: opaque, in the landed page's own colour, taking the clicks meant for
/// the page under it; it goes with a 0.12 s Core Animation fade when the chain settles (at once for a click or a key,
/// or with Reduce Motion). Never a picture of a page.
struct PresentationCover: NSViewRepresentable {
  let hold: AppState.PresentationHold?
  let fades: Bool
  let fallback: Color

  func makeNSView(context: Context) -> PresentationCoverView { PresentationCoverView() }

  func updateNSView(_ view: PresentationCoverView, context: Context) {
    let color = hold.map { $0.cover?.nsColor ?? NSColor(fallback) }
    view.update(color: color, fade: fades && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }
}

