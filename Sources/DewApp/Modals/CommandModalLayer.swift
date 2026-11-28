import DewCore
import SwiftUI

/// The command system's modal layer: backdrop, then the current modal
/// centred horizontally at its width / top offset (`ModalLayout`) below the top bar, with `glassPanelShadow()`
/// (`withElevation(.high)` before macOS 26).
/// Put it above the window content (below toasts). Popups are rendered by the shell's own modal layer.
struct CommandModalLayer: View {
  let system: CommandSystem
  let windowSize: CGSize
  var topBarHeight: CGFloat = 0
  /// The mini-window (by its page's tab) whose page card this layer covers; nil: the main window.
  var miniWindowTabID: UUID?

  /// Whether the layer shows a modal: popups are the shell's; a modal presented from a mini-window shows there
  /// (`ModalCenter.showingInMiniWindowTabID`), the others in the main window; ⌥⌘N's bar only in its own panel
  /// (`QuickSearchPanel`).
  static func showsContent(_ modals: ModalCenter, miniWindowTabID: UUID? = nil) -> Bool {
    guard let modal = modals.modal, !modal.isPopup, !modal.isQuickSearch else { return false }
    return modals.showingInMiniWindowTabID == miniWindowTabID
  }

  var body: some View {
    let modals = system.env.modals
    let shows = modals.modal != nil && Self.showsContent(modals, miniWindowTabID: miniWindowTabID)
    ZStack(alignment: .top) {
      ModalBackdropLayer(shown: shows, presentation: shows ? modals.modalID : nil,
                         blur: system.env.settings.settings.allowBlurBehindModals && modals.blurBackground,
                         registerWith: miniWindowTabID == nil ? system : nil) {
        modals.clickOut(keyboardShortcut: false)
      }
      if miniWindowTabID == nil, system.env.recentPages.isVisible {
        Color.clear.contentShape(Rectangle()).onTapGesture { system.env.recentPages.cancel() }
        RecentPagesSwitcherView(env: system.env, maxHeight: windowSize.height - 32)
          .frame(width: min(620, windowSize.width - 32))
          .glassPanelShadow()
          .padding(.top, max(16, (windowSize.height - min(CGFloat(system.env.recentPages.pages.count * 45 + 44), windowSize.height - 32)) / 2))
      }
      // The command bar: one card, kept between openings (hidden while it's closed), with a fresh model each time.
      let shownBar = shownCommandBar(modals, shows: shows)
      if let bar = shownBar ?? keptBar.bar {
        let shown = shownBar != nil
        let dimensions = ModalLayout.dimensions(for: bar.modal)
        let ownShadow = !LazySearchView.layoutEveryKey && LiquidGlass.isAvailable
        let barTopOffset = ModalLayout.topOffset(for: bar.modal, windowHeight: windowSize.height)
          + (ModalLayout.addsTopBarHeight(bar.modal) ? topBarHeight : 0)
        let tourLine = shown ? (system.env.context as? AppState)?.hints?.lazySearchLine : nil
        LazySearchView(model: bar.model, sessionID: bar.id, isShown: shown)
          .environment(\.lazySearchAboveBarTaken, tourLine != nil)
          .environment(\.lazySearchRoomAboveBar, barTopOffset)
          .barLinks(CommandModalContent.barLink(system.env))
          // The tour's first step, while it has Lazy Search open: its line sits above the bar, in the bar's own 💡 pill
          // (the tour's card steps aside meanwhile). Over the bar, not in its layout: the bar stays where it always is.
          // It comes in with the bar (the ask moving from the card to here should read as one).
          .overlay(alignment: .top) {
            if let line = tourLine {
              ModalHintPill(title: line, showAfter: 0, fadeInDuration: 0.2)
                .frame(height: ModalHintPill.lineHeight)
                .e2eFrame("lazySearch.tourLine")
                // Over the bar by its own height and a gap (an alignment guide here left it on the bar's field,
                // measured).
                .offset(y: -(ModalHintPill.lineHeight + 6))
                .allowsHitTesting(false)
            }
          }
          .environment(\.lazySearchDrawsOwnShadow, ownShadow)
          .frame(width: dimensions.width.map { min($0, windowSize.width) }, height: dimensions.height)
          .modifier(ModalPanelShadow(drawnByCard: ownShadow))
          .environment(\.panelShadowRoom, sideRoom(barWidth: dimensions.width))
          .lazySearchSideTip(model: bar.model, hints: shown ? (system.env.context as? AppState)?.hints : nil,
                             barWidth: dimensions.width.map { min($0, windowSize.width) } ?? 660,
                             barTopOffset: barTopOffset, windowSize: windowSize)
          .padding(.top, barTopOffset)
          .opacity(shown ? 1 : 0)
          .allowsHitTesting(shown)
          // Not `.accessibilityHidden(!shown)` here: on the open card, `false` overrode what's hidden inside it (⌘K's
          // Replace chip, which doesn't apply there, was read by VoiceOver). The closed card hides its own parts
          // (`LazySearchView.isShown`).
          .environment(\.e2eFramesHidden, !shown)
      }
      if let modal = modals.modal, shows, shownBar == nil {

        let dimensions = ModalLayout.dimensions(for: modal)
        // Lazy Search's card draws its shadow round its own frame (`LazySearchView.drawsOwnShadow`), not through
        // `glassPanelShadow`'s preference and GeometryReader, which ran again on every result update.
        let ownShadow = modal.isLazySearch && !LazySearchView.layoutEveryKey && LiquidGlass.isAvailable
        CommandModalContent(system: system, modal: modal, modalID: modals.modalID, windowSize: windowSize, topBarHeight: topBarHeight)
          .environment(\.lazySearchDrawsOwnShadow, ownShadow)
          .environment(\.lazySearchRoomAboveBar, ModalLayout.topOffset(for: modal, windowHeight: windowSize.height)
            + (ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0))
          // Each presentation starts afresh: every modal's own state (`@State`, a field's text and focus) goes with it.
          .id(modals.modalID)
          .frame(width: dimensions.width.map { min($0, windowSize.width) }, height: dimensions.height)
          .modifier(ModalPanelShadow(drawnByCard: ownShadow))
          // Only Lazy Search fills its frame's width; another modal's card may be narrower than its frame.
          .environment(\.panelShadowRoom, modal.isLazySearch ? sideRoom(barWidth: dimensions.width) : .none)
          .padding(.top, ModalLayout.topOffset(for: modal, windowHeight: windowSize.height))
          .padding(.top, ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0)
      }
    }
    .frame(width: windowSize.width, height: windowSize.height, alignment: .top)
    .environment(\.commandEnvironment, system.env)
    .environment(\.commandImageCache, system.imageCache)
  }

  /// The room Lazy Search's centred card leaves at the window's sides, where its shadow fades out (`panelShadowRoom`) instead of
  /// ending at the window's edge: in a narrow window the bar comes within its shadow's reach of the sides, or fills
  /// the window. Nothing moves or resizes for it. None for a card without a set width.
  private func sideRoom(barWidth: CGFloat?) -> ShadowFade {
    guard let barWidth else { return .none }
    let gap = max(0, (windowSize.width - min(barWidth, windowSize.width)) / 2)
    return ShadowFade(leading: gap, trailing: gap)
  }

  // MARK: The kept command bar

  /// `DEW_COMMAND_CARD_FRESH=1`, or the palette cache's own switch (`DEW_PALETTE_CACHE_OFF=1`, which this builds on):
  /// the command bar's card is made afresh at every opening, as every other modal is (`.id(modalID)`).
  static let rebuildsCommandBar = ProcessInfo.processInfo.environment["DEW_COMMAND_CARD_FRESH"] == "1"
    || CommandRegistry.fixedRowCacheOff

  /// The last command bar this layer showed: its card stays in the layer, hidden, and the next opening shows it again
  /// with that opening's model (`LazySearchView.isShown`). Not observed: only the layer's own body sets it, as it shows
  /// a bar, so the card's place in the tree is the same from its first frame on.
  @State private var keptBar = KeptCommandBar()

  /// The command bar being shown here: Lazy Search, ⌘K's command list, ⌘T's and Space's bars (all `.lazySearch`), in a
  /// browser window. A mini-window's layer makes its bar afresh each time (it has its own layer, and a kept card there
  /// would stay in every mini-window).
  private func shownCommandBar(_ modals: ModalCenter, shows: Bool) -> KeptCommandBar.Bar? {
    guard !Self.rebuildsCommandBar, miniWindowTabID == nil, shows, let modal = modals.modal,
          case .lazySearch(let request) = modal else { return nil }
    let bar = KeptCommandBar.Bar(id: modals.modalID, model: system.lazySearchModel(modalID: modals.modalID, request: request), modal: modal)
    keptBar.bar = bar
    return bar
  }
}

/// `CommandModalLayer`'s last command bar (a box, so setting it doesn't redraw the layer).
@MainActor
final class KeptCommandBar {
  struct Bar {
    /// Its presentation (`ModalCenter.modalID`).
    let id: UUID
    let model: LazySearchModel
    let modal: Modal
  }

  var bar: Bar?
}

/// Anchors a contextual Site Search or Ask Hindsight side tip beside its measured visible row, or centered above the
/// bar when the window does not have enough right-side room for the whole card without clipping.
private struct LazySearchSideTipModifier: ViewModifier {
  let model: LazySearchModel
  let hints: HintSystem?
  let barWidth: CGFloat
  let barTopOffset: CGFloat
  let windowSize: CGSize

  @State private var viewportFrame: CGRect = .zero
  @State private var targetRow: LazySearchTipTargetRowFrame?

  private static let cardWidth: CGFloat = 273  // 244 interior + 22 padding + 7 beak
  private static let barGap: CGFloat = 10
  private static let estimatedCardHeight: CGFloat = 96
  private static let defaultTipY: CGFloat = 22
  private static let maxTipY: CGFloat = 54

  func body(content: Content) -> some View {
    let sideModel: HintCardModel? = {
      guard let hints, hints.lazySearchLine == nil else { return nil }
      return hints.lazySearchSideTip(for: model)
    }()
    let targetOptionID: String? = switch sideModel?.hint {
    case .siteSearch:
      model.tabTargetIndex.flatMap { i in model.flatOptions.indices.contains(i) ? model.flatOptions[i].id : nil }
    case .hindsight:
      model.flatOptions.first(where: \.fromHindsight)?.id
    default:
      nil
    }
    let measuredRowFrame: CGRect? = {
      guard let targetOptionID, let targetRow, targetRow.optionID == targetOptionID, !targetRow.frame.isEmpty else { return nil }
      return targetRow.frame
    }()
    let rowVisible: Bool = {
      guard let row = measuredRowFrame, !viewportFrame.isEmpty else { return false }
      return row.midY >= viewportFrame.minY && row.midY <= viewportFrame.maxY
    }()
    let rightSpace = (windowSize.width - barWidth) / 2
    let fitsWidth = rightSpace >= Self.cardWidth + Self.barGap + 8
    // Place beside the row only when there is right-side room AND the leading beak can reach the measured row's center
    // without clamping above it; otherwise fall back to centered above the bar.
    let sidePlacement: (cardY: CGFloat, tipY: CGFloat)? = {
      guard fitsWidth, let row = measuredRowFrame else { return nil }
      let maxCardY = max(0, windowSize.height - barTopOffset - Self.estimatedCardHeight - 12)
      let cardY = max(0, min(row.midY - Self.defaultTipY, maxCardY))
      let idealTipY = row.midY - cardY
      guard idealTipY >= Self.defaultTipY - 1, idealTipY <= Self.maxTipY + 1 else { return nil }
      return (cardY, min(max(idealTipY, Self.defaultTipY), Self.maxTipY))
    }()
    let showsRight = sidePlacement != nil
    content
      .environment(\.lazySearchTipTargetOptionID, targetOptionID)
      .coordinateSpace(name: LazySearchTipGeometry.space)
      .onPreferenceChange(LazySearchViewportFrameKey.self) { viewportFrame = $0 }
      .onPreferenceChange(LazySearchTipTargetRowFrameKey.self) { targetRow = $0 }
      .overlay(alignment: showsRight ? .topTrailing : .top) {
        if let hints, let sideModel, rowVisible {
          if let placement = sidePlacement {
            LazySearchSideTipCard(model: sideModel, side: .leading, tipY: placement.tipY, gotIt: {
              hints.retireContextualTip(sideModel.hint, mastered: false)
            }, turnOffTips: { hints.turnOffTips() })
            .e2eFrame("lazySearch.sideTip")
            .offset(x: Self.cardWidth + Self.barGap, y: placement.cardY)
          } else if model.answerAboveBar == nil {
            // (Over the bar, unless the answer is there: it waits for the answer to go.)
            LazySearchSideTipCard(model: sideModel, side: nil, gotIt: {
              hints.retireContextualTip(sideModel.hint, mastered: false)
            }, turnOffTips: { hints.turnOffTips() })
            .e2eFrame("lazySearch.sideTip")
            .offset(y: max(-92, -barTopOffset + 8))
          }
        }
      }
  }
}

private extension View {
  func lazySearchSideTip(model: LazySearchModel, hints: HintSystem?, barWidth: CGFloat, barTopOffset: CGFloat,
                         windowSize: CGSize) -> some View {
    modifier(LazySearchSideTipModifier(model: model, hints: hints, barWidth: barWidth, barTopOffset: barTopOffset,
                                       windowSize: windowSize))
  }
}

/// Hosts `CommandModalLayer` in its own `NSHostingView`, placed where the layer sits in the window's root view.
///
/// The command bar re-renders on every keystroke. Inside the window's root hosting view each of those updates also ran
/// the root's layout, hover hit-testing and display-list passes over the whole shell (sidebar, top bar, pages); its own
/// hosting view keeps that work proportional to the modal. While no command modal shows, the view is transparent to
/// clicks and hover. The environment the modals read (palette, colour scheme, animation policy) is forwarded.
struct CommandModalLayerHost: NSViewRepresentable {
  let system: CommandSystem
  let windowSize: CGSize
  var topBarHeight: CGFloat = 0
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy

  private var root: CommandModalLayerRoot {
    CommandModalLayerRoot(system: system, windowSize: windowSize, topBarHeight: topBarHeight, palette: palette, colorScheme: colorScheme,
                          animationPolicy: animationPolicy)
  }

  func makeNSView(context: Context) -> CommandModalHostingView {
    let view = CommandModalHostingView(rootView: root)
    view.sizingOptions = []
    view.safeAreaRegions = []
    let modals = system.env.modals
    let recentPages = system.env.recentPages
    view.receivesEvents = { [weak modals, weak recentPages] in
      recentPages?.isVisible == true || (modals.map { CommandModalLayer.showsContent($0) } ?? false)
    }
    system.modalHostingViewInRoot = view
    return view
  }

  func updateNSView(_ view: CommandModalHostingView, context: Context) {
    view.rootView = root
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: CommandModalHostingView, context: Context) -> CGSize? { windowSize }
}

/// `CommandModalLayerHost`'s root view.
struct CommandModalLayerRoot: View {
  let system: CommandSystem
  let windowSize: CGSize
  let topBarHeight: CGFloat
  let palette: Palette?
  let colorScheme: ColorScheme
  let animationPolicy: AnimationPolicy

  var body: some View {
    CommandModalLayer(system: system, windowSize: windowSize, topBarHeight: topBarHeight)
      .environment(palette)
      .environment(\.colorScheme, colorScheme)
      .environment(\.animationPolicy, animationPolicy)
      .e2eAppearsActive()
      // Over the shell's own modals (Lazy Search opened over Peek): its tooltips show while one of those is up.
      .dewToolTipLayer(.modal)
      .ignoresSafeArea()
  }
}

/// A modal card's `glassPanelShadow`, unless the card draws its own (Lazy Search's, `lazySearchDrawsOwnShadow`).
/// Only the pre-macOS-26 elevation shadow needs `.compositingGroup()` here; on macOS 26+ the shadow sits behind
/// the card in a separate background shape (`GlassPanelShadow`), so flattening the entire modal offscreen was wasted work.
private struct ModalPanelShadow: ViewModifier {
  let drawnByCard: Bool

  func body(content: Content) -> some View {
    if drawnByCard {
      content
    } else if LiquidGlass.isAvailable {
      content.glassPanelShadow()
    } else {
      content.compositingGroup().glassPanelShadow()
    }
  }
}

/// Passes clicks / hover through to the window's content while no command modal shows.
final class CommandModalHostingView: NSHostingView<CommandModalLayerRoot> {
  var receivesEvents: () -> Bool = { false }
  /// Where a scroll's first event went, and when and where its last one came (weak: the view may go with its modal).
  private var scroll = ScrollHitMemory()

  /// The max glass twin: in a window lying opaque over its desktop picture, the bar's host reports itself opaque, so a
  /// close's redraw stops at it instead of reaching the window frame; `nomodalopaque` turns it off,
  /// the `modalopaque` measuring switch on everywhere. Asked of this host's own window (`liesOpaque`), never of another
  /// window's. Its layer stays non-opaque, so nothing turns black.
  override var isOpaque: Bool {
    MaxGlass.tests.contains("modalopaque")
      || (MaxGlassWallpaperView.liesOpaque(window) && !MaxGlass.tests.contains("nomodalopaque"))
      || super.isOpaque
  }

  /// Layout passes of the modal layer's host and their main-thread time (perf harness, E2E counters).
  static var layouts = 0
  static var layoutMs = 0.0

  override func layout() {
    let t0 = CACurrentMediaTime()
    super.layout()
    Self.layouts += 1
    Self.layoutMs += (CACurrentMediaTime() - t0) * 1000
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard receivesEvents() else { return nil }
    return scroll.hitTest(point, in: self) { super.hitTest($0) }
  }
}

/// A scroll's later events go where its first went: SwiftUI's hit test of the Workspaces sheet (every page row a button
/// with a drag, on every card) took most of a frame, and the window asked it again on every event of a scroll. For the command modals' hosting view,
/// in the root (`CommandModalHostingView`) or in its own layer (`CommandLayerHostingView`).
@MainActor
struct ScrollHitMemory {
  private weak var target: NSView?
  private var last: (time: TimeInterval, at: NSPoint)?

  /// `view`'s hit test at `point`: for a scroll's later events, the view its first event found (`fresh` otherwise). Only
  /// while a scroll event is being dispatched (`DewApplication.eventInDispatch`): a hit test asked between events (`dew ui
  /// click` reading what's at a point, `DewBackgroundMenus`) is always fresh, never the target of a scroll that ended.
  mutating func hitTest(_ point: NSPoint, in view: NSView, fresh: (NSPoint) -> NSView?) -> NSView? {
    guard let event = DewApplication.eventInDispatch, event.type == .scrollWheel else { return fresh(point) }
    let continues = event.phase == .changed || event.phase == .ended || event.phase == .cancelled || !event.momentumPhase.isEmpty
      // A wheel's ticks (no phases) close together, the pointer still, are one scroll too.
      || (event.phase.isEmpty && (last.map { event.timestamp - $0.time < 0.25 && $0.at == event.locationInWindow } ?? false))
    last = (event.timestamp, event.locationInWindow)
    if continues, let target, target.window === view.window { return target }
    let hit = fresh(point)
    target = hit
    return hit
  }
}

/// `ModalBackdrop` fading in (slowSmooth) and out (fastSnap) on Core Animation, as the opacity transition it replaces.
/// Faded by SwiftUI, the backdrop's opacity changed the modal layer's hosting view on each of the ~77 frames of a ⌘T's
/// fade, and the window laid out and committed for every one: about 80 ms of main-thread time a ⌘T, sharing the thread
/// with the first letters typed (shell-perf). Here it's in a hosting view of its own, kept while no modal
/// shows (hidden then, and transparent to clicks), whose alpha the render server animates; it's made afresh at each
/// showing (its peek state starts over, as when the transition inserted it).
struct ModalBackdropLayer: NSViewRepresentable {
  let shown: Bool
  /// The modal it's behind (`ModalCenter.modalID`), while shown.
  var presentation: UUID? = nil
  var blur: Bool
  /// The command system the backdrop signs in with while it shows (`CommandSystem.modalBackdrop`): each window has its
  /// own layer, and the one showing a modal is the one the Workspaces sheet's close takes down at once.
  var registerWith: CommandSystem? = nil
  let tap: () -> Void
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy

  func makeNSView(context: Context) -> ModalBackdropNSView { ModalBackdropNSView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ModalBackdropNSView, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ view: ModalBackdropNSView, context: Context) {
    if shown { registerWith?.modalBackdrop = view }
    view.update(shown: shown, presentation: presentation, blur: blur, palette: palette, colorScheme: colorScheme,
                animationPolicy: animationPolicy, tap: tap)
  }
}

private struct ModalBackdropRoot: View {
  let showing: Int
  let blur: Bool
  let palette: Palette?
  let colorScheme: ColorScheme
  let animationPolicy: AnimationPolicy
  let tap: () -> Void
  let ready: Bool

  var body: some View {
    if ready {
      ModalBackdrop(blur: blur, tap: tap)
        .id(showing)
        .environment(palette)
        .environment(\.colorScheme, colorScheme)
        .environment(\.animationPolicy, animationPolicy)
    }
  }
}

/// Native AppKit/Core Animation non-blurred modal backdrop: replicates `Color.dynamic(0.6/0.4) @ 0.3 luminosity` +
/// `DarkerSurface` (`black @ 0.08 luminosity`, `#D6D6D6 @ 0.45 colorBurn`) with three direct blend sublayers and
/// `allowsGroupOpacity = false` (zero full-window SwiftUI `NSHostingView` teardown/rebuild on every modal open/close).
private final class ModalBackdropToneView: NSView {
  var onTap: () -> Void = {}
  private let greyLayer = CALayer()
  private let blackLayer = CALayer()
  private let burnLayer = CALayer()
  private var dark: Bool?
  private var pressedAt: NSPoint?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    let noActions: [String: CAAction] = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull()]
    layer?.allowsGroupOpacity = false
    greyLayer.compositingFilter = "luminosityBlendMode"
    greyLayer.actions = noActions
    blackLayer.compositingFilter = "luminosityBlendMode"
    blackLayer.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
    blackLayer.actions = noActions
    burnLayer.compositingFilter = "colorBurnBlendMode"
    burnLayer.backgroundColor = NSColor(srgbRed: 0xD6 / 255, green: 0xD6 / 255, blue: 0xD6 / 255, alpha: 0.45).cgColor
    burnLayer.actions = noActions
    for sub in [greyLayer, blackLayer, burnLayer] {
      layer?.addSublayer(sub)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func update(dark: Bool, tap: @escaping () -> Void) {
    onTap = tap
    guard self.dark != dark else { return }
    self.dark = dark
    let v: CGFloat = dark ? 0.4 : 0.6
    greyLayer.backgroundColor = NSColor(srgbRed: v, green: v, blue: v, alpha: 0.3).cgColor
  }

  func resetPress() {
    pressedAt = nil
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func layout() {
    super.layout()
    for sub in [greyLayer, blackLayer, burnLayer] where sub.frame != bounds {
      sub.frame = bounds
    }
  }

  // Pointer action: backdrop-click
  override func mouseDown(with event: NSEvent) {
    pressedAt = event.locationInWindow
  }

  // Pointer action: backdrop-click
  override func mouseDragged(with event: NSEvent) {
    guard let start = pressedAt else { return }
    if hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 10 {
      pressedAt = nil
    }
  }

  // Pointer action: backdrop-click
  override func mouseUp(with event: NSEvent) {
    guard pressedAt != nil else { return }
    pressedAt = nil
    // In CommandLayer, modal cards sit in the window's frame view (`contentView.superview`), above `contentView`.
    let root = window?.contentView?.superview ?? window?.contentView
    guard let hit = root?.hitTest(event.locationInWindow), hit === self || hit.isDescendant(of: self) else { return }
    onTap()
  }
}

final class ModalBackdropNSView: NSView {
  private struct Inputs: Equatable {
    var showing: Int
    var presentation: UUID?
    var blur: Bool
    var palette: ObjectIdentifier?
    var colorScheme: ColorScheme
    var animationPolicy: AnimationPolicy
  }

  private let toneView = ModalBackdropToneView()
  /// SwiftUI host created lazily only when "Blur Background behind the Lazy Search" is enabled.
  private var blurHost: NSHostingView<ModalBackdropRoot>?
  private var usingBlur = false
  private var shown = false
  /// Counts showings: the blurred backdrop's identity, so each starts afresh.
  private var showing = 0
  /// Counts fades: only the latest one's completion may hide the surface (a replaced fade's completion runs too: Esc
  /// during the fade in).
  private var fade = 0
  private var lastInputs: Inputs?
  private var onTap: () -> Void = {}

  private var activeSurface: NSView { usingBlur ? (blurHost ?? toneView) : toneView }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    toneView.alphaValue = 0
    toneView.isHidden = true
    addSubview(toneView)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layout() {
    super.layout()
    toneView.frame = bounds
    blurHost?.frame = bounds
  }

  override func hitTest(_ point: NSPoint) -> NSView? { shown ? super.hitTest(point) : nil }

  /// The backdrop's opacity on screen now (the render server's, mid-fade), for E2E.
  var e2eHostOpacity: Float? {
    let view = activeSurface
    return view.isHidden ? 0 : view.layer.map { $0.presentation()?.opacity ?? $0.opacity }
  }

  private func ensureBlurHost() -> NSHostingView<ModalBackdropRoot> {
    if let blurHost { return blurHost }
    let host = NSHostingView(rootView: ModalBackdropRoot(showing: 0, blur: true, palette: nil, colorScheme: .light,
                                                         animationPolicy: .app, tap: {}, ready: false))
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.alphaValue = 0
    host.isHidden = true
    host.frame = bounds
    addSubview(host)
    blurHost = host
    return host
  }

  func update(shown: Bool, presentation: UUID?, blur: Bool, palette: Palette?, colorScheme: ColorScheme,
              animationPolicy: AnimationPolicy, tap: @escaping () -> Void) {
    // Gone ahead of its modal's clearing (`hideNow`): an update before the clear still says shown for that modal, and
    // must not bring it back. Any other update ends the hold: the clear's, or a modal presented since.
    if let faded = fadedPresentation {
      if shown && presentation == faded { return }
      fadedPresentation = nil
    }
    // Hidden and staying hidden: nothing to draw or rebuild on unrelated command-layer updates.
    if !shown && !self.shown { return }
    if shown { self.presentation = presentation }
    let freshShow = shown && !self.shown
    if freshShow { showing += 1 }
    if shown {
      onTap = tap
      if blur {
        let host = ensureBlurHost()
        if !usingBlur {
          toneView.layer?.removeAllAnimations()
          toneView.alphaValue = 0
          toneView.isHidden = true
          toneView.resetPress()
          host.alphaValue = self.shown ? 1 : 0
          host.isHidden = !self.shown
          usingBlur = true
        }
        let inputs = Inputs(showing: showing, presentation: presentation, blur: true,
                            palette: palette.map(ObjectIdentifier.init), colorScheme: colorScheme,
                            animationPolicy: animationPolicy)
        if inputs != lastInputs {
          lastInputs = inputs
          host.rootView = ModalBackdropRoot(showing: showing, blur: true, palette: palette, colorScheme: colorScheme,
                                            animationPolicy: animationPolicy, tap: { [weak self] in self?.onTap() }, ready: true)
        }
      } else {
        if usingBlur {
          blurHost?.layer?.removeAllAnimations()
          blurHost?.alphaValue = 0
          blurHost?.isHidden = true
          blurHost?.rootView = ModalBackdropRoot(showing: 0, blur: true, palette: nil, colorScheme: colorScheme,
                                                 animationPolicy: animationPolicy, tap: {}, ready: false)
          lastInputs = nil
          toneView.alphaValue = self.shown ? 1 : 0
          toneView.isHidden = !self.shown
          usingBlur = false
        }
        if freshShow { toneView.resetPress() }
        toneView.update(dark: colorScheme == .dark, tap: { [weak self] in self?.onTap() })
      }
    }
    guard shown != self.shown else { return }
    self.shown = shown
    let surface = activeSurface
    if shown { surface.isHidden = false }
    fade += 1
    let generation = fade
    NSAnimationContext.animate(shown ? Motion.slowSmooth : Motion.fastSnap) {
      surface.animator().alphaValue = shown ? 1 : 0
    } completion: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.fade == generation, !self.shown else { return }
        surface.isHidden = true
      }
    }
  }

  /// The modal it's behind, and the one it went early for, until an update for another (or none).
  private var presentation: UUID?
  private var fadedPresentation: UUID?

  /// Gone now, with no fade, ahead of the update that clears the modal (`CommandSystem.hideModalLayerUntilCommitted`):
  /// the layer it's in is hidden with the Workspaces sheet, and a fade out still running when the layer showed again a
  /// frame or so later brought the dim back for a moment (the close's flicker, 2026-11-17).
  func hideNow() {
    guard shown else { return }
    fadedPresentation = presentation
    shown = false
    fade += 1
    toneView.resetPress()
    toneView.layer?.removeAllAnimations()
    toneView.alphaValue = 0
    toneView.isHidden = true
    blurHost?.layer?.removeAllAnimations()
    blurHost?.alphaValue = 0
    blurHost?.isHidden = true
  }
}

/// Backdrop: luminosity tone + darken, or (Preferences › Advanced "Blur Background behind the Lazy Search") the frame's
/// frost (`PageFrost`; before macOS 26 a 60 pt blur) that clears while the pointer rests on it (peek), restored on exit.
/// Click → click-out.
struct ModalBackdrop: View {
  var blur: Bool
  let tap: () -> Void
  @State private var peeking = false
  @State private var peekEnabled = false
  @State private var hoverTask: Task<Void, Never>?

  var body: some View {
    ZStack {
      if blur && LiquidGlass.isAvailable {
        PageFrost()
          .opacity(peeking ? 0 : 1)
          .animationWrapper(peeking ? .slowSmooth : .fastSnap, value: peeking)
      } else if blur {
        GlassEffect(blendingMode: .withinWindow, toned: false, blurRadius: 60)
          .saturation(1.4)
          .opacity(peeking ? 0 : 1)
          .animationWrapper(peeking ? .slowSmooth : .fastSnap, value: peeking)
      } else {
        Color.dynamic(light: Color(white: 0.6), dark: Color(white: 0.4)).opacity(0.3).blendMode(.luminosity)
        DarkerSurface()
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: tap)
    // Pointer action: dialog-blur
    .onHover { hovering in
      hoverTask?.cancel()
      guard blur, peekEnabled else { return }
      if hovering {
        hoverTask = Task { @MainActor in
          do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
          peeking = true
        }
      } else {
        peeking = false
      }
    }
    .task {
      try? await Task.sleep(nanoseconds: 100_000_000)
      peekEnabled = true
    }
  }
}

/// `ModalSwitch`: the view for each modal case.
struct CommandModalContent: View {
  let system: CommandSystem
  let modal: Modal
  let modalID: UUID
  let windowSize: CGSize
  /// The top bar above the layer's modals (the report sheet keeps clear of it: `ReportSheetRoom`; the Workspaces sheet
  /// sizes itself from the window less it).
  var topBarHeight: CGFloat = 0

  private var env: CommandEnvironment { system.env }

  /// A link in the bar (a rates credit's licence) opens as a Dew page, as Dew Agent's links do, and the bar closes (not the default browser). The kept card's too (`CommandModalLayer`).
  static func barLink(_ env: CommandEnvironment) -> @MainActor (URL) -> OpenURLAction.Result {
    { [env] url in
      guard let app = env.context as? AppState, let web = DewAgentLinkPolicy.webURL(url) else { return .discarded }
      env.modals.dismiss()
      _ = app.actions.createTab(in: app.currentWorkspace, url: web, switchToTab: true, displayInSideView: false)
      return .handled
    }
  }

  var body: some View {
    switch modal {
    case .lazySearch(let request):
      let lazyModel = system.lazySearchModel(modalID: modalID, request: request)
      let tourLine = (env.context as? AppState)?.hints?.lazySearchLine
      LazySearchView(model: lazyModel, sessionID: modalID)
        .environment(\.lazySearchAboveBarTaken, tourLine != nil)
        .barLinks(Self.barLink(env))
        // The tour's first step, while it has Lazy Search open: its line sits above the bar, in the bar's own 💡 pill (the
        // tour's card steps aside meanwhile). Over the bar, not in its layout: the bar stays where it always is.
        .overlay(alignment: .top) {
          if let line = tourLine {
            ModalHintPill(title: line, showAfter: 0, fadeInDuration: 0.2)
              .frame(height: ModalHintPill.lineHeight)
              .e2eFrame("lazySearch.tourLine")
              .offset(y: -(ModalHintPill.lineHeight + 6))
              .allowsHitTesting(false)
          }
        }
        .lazySearchSideTip(model: lazyModel, hints: (env.context as? AppState)?.hints,
                           barWidth: ModalLayout.dimensions(for: modal).width.map { min($0, windowSize.width) } ?? 660,
                           barTopOffset: ModalLayout.topOffset(for: modal, windowHeight: windowSize.height)
                             + (ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0),
                           windowSize: windowSize)

    case .sensitiveOperation(let operation):
      ModalDialogView(title: operation.presentedTitle, icon: operation.presentedIcon, text: operation.message,
                      buttons: operation.presentedButtons { [env] in env.modals.dismiss() },
                      style: operation.large ? .wide : .skinny)

    case .accountPreferences(let category):
      PreferencesModalView(env: env, selected: category, sites: system.sitePreferences,
                           passwords: system.passwords.map { passwords in { AnyView(passwords.managerView()) } },
                           profiles: (env.context as? AppState).map { app in { AnyView(ProfilesPreferencesView(app: app, env: env)) } },
                           // The Lazy Search glass from macOS 26 (2026-10-29).
                           surface: LiquidGlass.isAvailable ? AnyView(PanelGlass(cornerRadius: SettingsMetrics.sheetRadius, rimInset: 1)) : nil,
                           // Theme's cards show the setup's pictures of each look, on its example app (2026-10-30).
                           // Drawn once each and shown as stills (`SettingsLookPicture`).
                           lookThumbnail: { look, width in AnyView(SettingsLookPicture(look: look, width: width)) },
                           appIcons: AppIconController.shared.choices,
                           // A confirmation over Settings (`SettingsSheet`): the alert look, Settings left open under it.
                           dialog: { operation, close in
                             AnyView(ModalDialogView(title: operation.presentedTitle, icon: operation.presentedIcon, text: operation.message,
                                                     buttons: operation.presentedButtons(dismiss: close),
                                                     style: operation.large ? .wide : .skinny))
                           },
                           // Sign in over Settings, which stays on Account (2026-11-18).
                           signIn: { close in AnyView(SignInModalView(close: close)) })
        // Account's member card: the app icon they picked, kept current as the Dock's is (pick and Mac mode).
        .environment(\.memberCardLogo, AnyView(DewLogoImage()))
        // Settings › Shortcuts' keys as Lazy Search's glass keycaps (2026-11-27).
        .environment(\.glassKeys) { AnyView(BarKeys(tokens: $0, emphasized: true)) }

    case .preferencesList:
      if let sites = system.sitePreferences {
        SitePreferencesModalView(sites: sites, env: env)
          .glassPanelFrame(cornerRadius: SettingsMetrics.sheetRadius, inset: 1)  // still solid, under panelOverlay
      } else {
        ModalStubView(title: modal.screenName)
      }

    case .archivedWorkspaces:
      ArchivedWorkspacesModalView(env: env)

    case .workspaceOverview:
      if let app = env.context as? AppState {
        WorkspaceOverviewModalView(app: app, env: env, size: WorkspaceOverviewLayout.size(in: windowSize, topBarHeight: topBarHeight))
      }

    case .shelves:
      ShelvesModalView(env: env)

    case .shelfPicker(let request):
      ShelfPickerModalView(request: request)

    case .appletPicker:
      AppletPickerModalView(env: env)

    case .modalAlert(let content, let large):
      ModalDialogView(title: content.title, icon: content.icon, text: content.text, horizontalFlipIcon: content.horizontalFlipIcon,
                      buttons: content.buttons, style: large ? .wide : .skinny)

    case .quitting:
      ModalDialogView(title: "Quitting Dew?", icon: .symbol("👋"), text: AlertCatalogue.quitting(activeDownloads: env.context.activeDownloadCount,
                                                                                    dewAgentChats: env.context.dewAgentRunningChatCount),
                      keyboardShortcuts: ["command", "Q"])

    case .setSearchEngine(let engine):
      ModalDialogView(title: "Change default search engine", icon: engine.logoIcon, text: "Set **\(engine.name)** as your default search engine?",
                      buttons: [
                        // The title already says default.
                        ModalButton(title: "Use \(engine.name)", style: .mainAction) { [env] in
                          env.settings.settings.preferredSearchEngine = engine
                          env.modals.dismiss()
                        },
                        ModalButton(title: "Cancel", style: .cancelAction) { [env] in env.modals.dismiss() },
                      ])

    case .displayCapturePermissionPrompt(let host, let share, let deny):
      ModalDialogView(title: "Share your screen?", icon: .symbol("rectangle.inset.filled.on.rectangle"),
                      text: "\(host) is requesting to share your screen",
                      buttons: [
                        ModalButton(title: share.title, style: .mainAction, action: share.injecting { [env] in env.modals.dismiss() }.action),
                        ModalButton(title: deny.title, style: .cancelAction, action: deny.injecting { [env] in env.modals.dismiss() }.action),
                      ])

    case .deleteWorkspace(let selection):
      let copy = AlertCatalogue.deleteWorkspace(selection, context: env.context)
      ModalDialogView(title: "Are you sure?", icon: .symbol("trash.fill"), iconColor: .mildDanger, text: copy.text, buttons: [
        ModalButton(title: copy.mainTitle, style: .mildDanger) { [env] in Self.deleteWorkspaces(selection, env: env) },
        ModalButton(title: "Cancel", style: .cancelAction) { [env] in env.modals.present(.archivedWorkspaces) },
      ])

    // MARK: - Ported list/dialog modals

    case .renameTab(let tabID):
      RenameTabModalView(tabID: tabID, initialText: env.context.tab(tabID)?.overriddenTitle ?? "")
        .glassPanelFrame(cornerRadius: RenameTabModalView.cornerRadius, inset: 1)  // still solid, under panelOverlay

    case .editLockedUrl(let tabID):
      EditLockedUrlModalView(tabID: tabID)

    case .clearTabs:
      ClearTabsModalView()

    case .changeSearchEngine:
      ChooseSearchEngineModalView()

    case .editCustomSearchEngine:
      EditCustomSearchEngineModalView()

    case .changePreferredColorScheme:
      ChangePreferredColorSchemeModalView()

    case .changeNotificationSetting:
      ChangeNotificationSettingModalView()

    case .help:
      HelpModalView()

    case .report(let request):
      ReportSheetView(request: request, room: ReportSheetRoom(windowHeight: windowSize.height, topBar: topBarHeight,
                                                              top: ModalLayout.topOffset(for: modal, windowHeight: windowSize.height)))

    case .reports(let code):
      ReportsModalView(code: code)

    case .workspaceMoveView(let target):
      WorkspaceMoveModalView(target: target)

    case .moveLinkRules(let workspaceID):
      if let app = env.context as? AppState { MoveLinkRulesModalView(app: app, workspaceID: workspaceID) }

    case .extensionLauncher:
      ExtensionLauncherModalView()

    case .spinner(let reason):
      SpinnerModalView(reason: reason)

    // MARK: - Backend/extension-runtime stubs (clearly labelled; no network, no real feature)

    case .workspaceInvite:
      BackendStubModalView(title: "Share workspace", icon: .symbol("person.2.fill"))

    case .profileView:
      ProfileModalView()

    case .signIn:
      SignInModalView()

    case .askForName:
      AskForNameModalView()

    case .planUpdated:
      BackendStubModalView(title: "You're in!", icon: .symbol("🎉"))

    case .proFallbackModal:
      BackendStubModalView(title: "You found a Pro feature! 🧡", icon: .symbol("star.fill"))

    case .autoSyncPreferences:
      AutoSyncPreferencesModalView()

    case .syncBrowserView(let importTypes):
      if let importer = system.importer {
        let top = ModalLayout.topOffset(for: modal, windowHeight: windowSize.height)
          + (ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0)
        let availableHeight = max(240, windowSize.height - top - SyncBrowserModalView.bottomClearance)
        SyncBrowserModalView(importer: importer,
                             flow: importer.flow(modalID: modalID, importTypes: importTypes),
                             height: min(SyncBrowserModalView.preferredHeight, availableHeight))
      } else {
        BackendStubModalView(title: "Migrate browser", icon: .symbol("arrow.triangle.2.circlepath.circle.fill"))
      }

    case .importView(let kind):
      switch kind {
      case .passwords:
        if let passwords = system.passwords {
          ImportPasswordsView(system: passwords)
        } else {
          BackendStubModalView(title: "Import your passwords into Dew!", icon: .symbol("key.fill"))
        }
      }

    case let .viewCredentials(host, username, action):
      if let passwords = system.passwords {
        ViewCredentialsModalView(system: passwords, host: host, username: username, action: action)
      } else {
        BackendStubModalView(title: "Search credentials", icon: .symbol("key.fill"))
      }

    case .viewCardCredentials(let action):
      if let autofill = system.passwords?.autofill {
        ViewCardsModalView(system: autofill, action: action)
      } else {
        BackendStubModalView(title: "View cards", icon: .symbol("creditcard.fill"))
      }

    case let .savePassword(host, username, password, editing):
      SavePasswordModalView(system: system.passwords, host: host, username: username, password: password, editing: editing)

    case .saveCardDetails(let tabID):
      SaveCardModalView(system: system.passwords?.autofill, tabID: tabID)

    case .saveAddress(let tabID):
      SaveAddressModalView(system: system.passwords?.autofill, tabID: tabID)

    case .addNewCreditCard:
      AddCardModalView(system: system.passwords?.autofill)

    case .downloadingUpdateModal:
      BackendStubModalView(title: "An update was found!", icon: .symbol("🙌"))

    case .chooseDefaultAdBlocker:
      if let extensions = system.extensions {
        ExtensionDefaultChooserView(system: extensions, kind: .adBlocker)
      } else {
        BackendStubModalView(title: "Choose an ad blocker", icon: .symbol("shield.checkerboard"), reason: .extensionRuntime)
      }

    case .chooseDefaultPasswordManager:
      if let extensions = system.extensions {
        ExtensionDefaultChooserView(system: extensions, kind: .passwordManager)
      } else {
        BackendStubModalView(title: "Choose a password manager", icon: .symbol("key.fill"), reason: .extensionRuntime)
      }

    case .openOtherApp(_, _, let appName):
      BackendStubModalView(title: "Opening \(appName)", icon: .symbol("arrow.up.forward.app.fill"), reason: .notPorted)

    case .installExtensionPrompt(let extensionName, let icon, _):
      if let extensions = system.extensions {
        ExtensionInstallPromptView(system: extensions, name: extensionName, icon: icon)
      } else {
        BackendStubModalView(title: "Install \(extensionName)", icon: icon, reason: .extensionRuntime)
      }

    case .extensionRequestPrompt:
      if let extensions = system.extensions, let request = extensions.pendingPrompt {
        ExtensionRequestPromptView(system: extensions, request: request)
      }

    case .extensionPermissionsPrompt(let extensionID):
      if let extensions = system.extensions {
        ExtensionPermissionsPromptView(system: extensions, extensionID: extensionID)
      }

    case .extensionPopup(let extensionID):
      if let extensions = system.extensions {
        ExtensionPopupCard(system: extensions, extensionID: extensionID, windowSize: windowSize)
      }

    default:
      ModalStubView(title: modal.screenName)
    }
  }

  static func deleteWorkspaces(_ selection: DeleteWorkspaceSelection, env: CommandEnvironment) {
    let ctx = env.context
    switch selection {
    case .single(let id):
      ctx.deleteWorkspace(id, undoable: false)
      if ctx.archivedWorkspaces.isEmpty { env.modals.dismiss() } else { env.modals.present(.archivedWorkspaces) }
    case .multiple:
      for workspace in ctx.archivedWorkspaces { ctx.deleteWorkspace(workspace.id, undoable: false) }
      env.modals.dismiss()
    }
  }
}

/// Placeholder for modals not ported yet (clearly labelled; replaced one by one).
struct ModalStubView: View {
  @Environment(\.commandEnvironment) private var env
  let title: String
  var body: some View {
    ModalDialogView(title: title, icon: .symbol("hammer.fill"), text: "This screen isn't in this build.",
                    buttons: [ModalButton(title: "Got it!", style: .mainAction) { [env] in env?.modals.dismiss() }])
  }
}

private extension View {
  /// A link in the bar (a rates credit's licence) goes through `open` instead of the system URL handler.
  func barLinks(_ open: @escaping @MainActor (URL) -> OpenURLAction.Result) -> some View {
    environment(\.openURL, OpenURLAction { url in open(url) })
  }
}
