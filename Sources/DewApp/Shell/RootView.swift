import AppKit
import DewCore
import SwiftUI

/// The main window's SwiftUI root: one coloured frame (palette.background), rounded content cards for the main and
/// side panes (the URL row on their toolbar band), the rest of the chrome drawn directly on the frame (stoplights row,
/// docked sidebar), overlays (the floating sidebar's panel, handle, modals, toasts).
struct RootView: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  /// The cheat sheet has been shown in this window: from then on it stays in the window while closed (`SideCardHost`).
  @State private var keptSide = KeptSidePanel()
  /// Where the right panel's side card is in its own host (`SideCardHost`): the parts drawn round it here follow it.
  @State private var sideMotion = SideCardMotion()
  /// This window is opaque under the max glass twin's own glass (the desktop picture or the plain frame); false while it's
  /// see-through with live glass (`MaxGlassWallpaperView` decides, per window, as the backdrop and the desktop change).
  @State private var wallpaperBacked = false

  var body: some View {
    let _ = ShellPerfCounters.noteRootBody()
    GeometryReader { proxy in
      let _ = Self.noteBody()
      let _ = ShellPerfCounters.noteRootContent()
      let geo = ShellGeometry(input(size: proxy.size))
      // The root's animated inputs (`ShellAnimations`). The key-window state isn't one of them unless the old whole-root
      // animations are switched on (`AppState.rootAnimationsWhole`): the dim and the custom stoplights read it themselves
      // (`keyWindowFade`), so a key change re-renders them and the toast layer, not the root.
      let whole = AppState.rootAnimationsWhole
      let motion = ShellMotionValues(geo: geo, app: app)
      // Not in incognito: Magic takes no colour from the page there.
      let focusGlass = app.focus.focusMode && app.preferences.colorScheme == .magic && !palette.incognito
        && !geo.input.sidebarVisible && !geo.input.topBarVisible
      ZStack(alignment: .topLeading) {
        // Our wallpaper glass: the desktop picture under everything (MaxGlassWallpaper). macOS 26 on: before it the
        // frame is solid, as it always was there, so no picture is laid and the window stays as it was. Not while the
        // first-launch intro plays (`app.signInIntro`): the card lies on the intro's glass, not the desktop, and its
        // own glass takes the ripple's light live, as it did before our glass became Dew\'s only glass (the intro untouched).
        if MaxGlass.mode == .own, LiquidGlass.isAvailable, app.signInIntro == nil {
          MaxGlassWallpaperBackground { wallpaperBacked = $0; app.maxGlassHost.wallpaperWindow = $0 }.frame(width: proxy.size.width, height: proxy.size.height)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        if app.showsWelcomeCard {
          // The window is the card while signed out, then for the setup after sign-in
          // (`MainWindowController.updateSignInCard`).
#if DEW_E2E
          if app.showsStandInDesktop { SetupStandInDesktop() }
#endif
          Group {
            if app.requiresSignIn {
              SignInModalView(welcomeWindow: true, windowCornerRadius: app.layout.windowCornerRadius)
            } else if let onboarding = app.onboarding {
              onboarding.view(cornerRadius: app.layout.windowCornerRadius)
            }
          }
          .environment(\.commandEnvironment, app.commandSystem?.env)
          .frame(width: proxy.size.width, height: proxy.size.height)
          // No removal transition: a card fading out after sign-in kept its fields (and their e2e frames) around.
        } else {
          shell(geo: geo, size: proxy.size, focusGlass: focusGlass)
        }
        // An extension popup hanging from its icon in the sidebar: over the pages and the floating sidebar, under modals.
        // The active window's (more windows: the command system's popups, command bar and keyboard modes are its).
        if !app.requiresSignIn, app.isActiveWindow, let extensions = app.extensions {
          extensions.anchoredPopupLayer(windowSize: proxy.size, topBarBottom: geo.topBar.maxY)
        }
        // Tips: the shown card's shadow, and the ring and line to the control it's about (the card itself is in a panel
        // of its own over the window, `HintPresenter`). Over the shell, under the modals; takes no clicks.
        if !app.showsWelcomeCard {
          HintOverlay(page: geo.mainCard)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        // The theme picker, over the shell and under the modals: the window around it is its preview.
        if !app.showsWelcomeCard, app.showsThemePicker {
          ThemePickerPanel(windowSize: proxy.size)
        }
        // Modal layers take clicks only while a modal is presented: a dismissed modal fades out, SwiftUI still
        // hit-tests views in a removal transition, and the fading backdrop swallowed the first click into the page for
        // ~150 ms after Esc / ⏎ / auto-dismiss. The shell's layer (Peek, the pages' questions, pop-ups) is drawn in a
        // layer of its own beside this view, under the command layer, so a change in a modal doesn't lay out the whole
        // shell (`ModalLayer.install`), as the command layer does; each is click- and hover-transparent while none of its
        // modals shows (`ModalLayerHostingView.hitTest`, `CommandLayerHostingView.hitTest`). In the root
        // (`DEW_PEEK_IN_ROOT=1`) the shell's layer is gated here.
        if AppState.peekInRoot, !app.requiresSignIn {
          ModalLayer(geometry: geo)
            .allowsHitTesting(app.cards.windowTop != nil)
            .dewToolTipLayer(.modal)
        }
        // The command modals are drawn in a layer of their own beside this view, so the bar's updates (each key typed
        // in it) don't lay out the whole shell (`CommandLayer`). `DEW_COMMAND_LAYER_IN_ROOT=1`: here, as before.
        if AppState.commandLayerInRoot, !app.requiresSignIn, app.isActiveWindow, let commands = app.commandSystem {
          // Modals sit below the top bar strip's laid-out height whether or not the URL row shows.
          commands.modalLayer(windowSize: proxy.size, topBarHeight: geo.topBar.maxY)
        }
        // The toast stack is drawn in a layer of its own beside this view, so a toast posted, dismissed or updated (a
        // download's progress) doesn't lay out the whole shell (`ToastLayer`); it fades with the window's key state on the
        // same curve. `DEW_TOASTS_IN_ROOT=1`: here, as before.
        if AppState.toastsInRoot {
          ToastStackView(keepsClearOfComposers: true)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
            .opacity(app.isKeyWindow ? 1 : 0)
            .allowsHitTesting(true)
        }
        // The inactive window's dim, over the command modals too: in their layer with them, unless they're here
        // (`WindowDimInCommandLayer`).
        if AppState.commandLayerInRoot {
          if whole {
            if app.showsInactiveDim {
              Color(white: 0.37).opacity(0.12).allowsHitTesting(false)
            }
          } else {
            KeyWindowDim()
          }
        }
      }
      // For the parts that fade with the key state themselves (`keyWindowFade`): the dim and the stoplights.
      .environment(\.shellMotion, whole ? nil : motion)
      // Where the side card is in its host, for the parts drawn round it (agents' glows and labels).
      .environment(sideMotion)
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
      // Mission Control is open: the whole window lightly blurred under the overlay's card (`MissionControlOverlays`).
      .overlay { MissionControlBlurLayer { app.missionControlBlur } }
      .modifier(ShellAnimations(values: whole ? motion.keyed(app.isKeyWindow) : motion))
      // The shell is about to move: the window holds its cursor rects until it has settled (`MainWindow.holdCursorRects`).
      // fastSnap ends 0.2 s in, focus mode's slowSmooth parts 0.6 s in (SwiftUI's own end, read from SwiftUICore): the
      // hold's first guess leaves room for slow frames, and each root layout of the motion keeps it on (`noteShellLayout`).
      // Focus mode's hold is its motion's own end and its layouts (`MainWindow.focusMotionHold`).
      // Not for the split screen's divider being dragged: its width follows the pointer, and the resize cursor must stay.
      .onChange(of: ShellMotionKey(geo: geo, focus: app.focus.focusMode, overlay: app.rightPanel.showHover)) { old, new in
        guard AnimationPolicy.app.enabled else { return }
        var widthOnly = new
        widthOnly.rightWidth = old.rightWidth
        if app.rightPanel.dividerDragging, widthOnly == old { return }
        if old.focus != new.focus {
          (app.window as? MainWindow)?.holdCursorRects(for: MainWindow.focusMotionHold, tail: MainWindow.focusMotionTail)
        } else {
          (app.window as? MainWindow)?.holdCursorRects(for: 0.6)
        }
      }
      // The floating sidebar's panel covers the pages while it's out (`updateMouseShield`), however it came or went: the
      // edge, ⌘S, the toolbar's button, the resize handle's double-click, an extension or a rename revealing it. A path
      // that changed it without asking left the pages ignoring the pointer, their hover and own pointer frozen.
      .onChange(of: SidebarShieldKey(shown: app.layout.showLeftPanel, floating: app.layout.leftPanelFloatingEnabled)) {
        app.updateMouseShield()
      }
    }
    .ignoresSafeArea()
    .environment(\.maxGlassWallpaperWindow, wallpaperBacked && app.signInIntro == nil)
    // The plain backdrop is Dew's own solid frame (`MaxGlassBackdrop`, ⌃⌥⌘G).
    .onChange(of: MaxGlassBackdrop.shared.backdrop, initial: true) { _, backdrop in
      if MaxGlass.mode == .own { app.forcesSolidFrame = backdrop == .plain }
    }
    // The window's light or dark look, read in a modifier of its own: a page colour that turns the window light or dark
    // (Magic) re-renders that modifier and what reads the look, not the whole shell's body (`RootColorScheme`). The
    // first-launch intro and the sign-in or setup card keep the root's own read, as before.
    .modifier(RootColorScheme(app: app, inRoot: rootReadsLook ? app.rootColorScheme : nil))
    .modifier(DisplayedTabsTriggers(app: app))
    .modifier(PaletteInputs(app: app))
    .modifier(RootSideEffects(app: app))
  }

  /// The root reads the window's look in its own body, as before: while the window is the card (the first-launch intro,
  /// the sign-in, setup), or with `DEW_RETHEME_IN_ROOT=1` (`AppState.rethemeInRoot`). Else `RootColorScheme` reads it.
  private var rootReadsLook: Bool { AppState.rethemeInRoot || app.showsWelcomeCard || app.signInIntro != nil }

  /// Frame, content holes, chrome and sidebar overlays.
  @ViewBuilder
  private func shell(geo: ShellGeometry, size: CGSize, focusGlass: Bool) -> some View {
    // Frame: Liquid Glass tinted with the palette background, or the solid palette background; in Magic + focus mode
    // with the chrome hidden it fades to an accent-tinted glass (`FrameBackground`).
#if DEW_E2E
    if app.showsStandInDesktop { StandInDesktopView() }
#endif
    FrameBackground(focusGlass: focusGlass, cornerRadius: app.layout.windowCornerRadius)
      .environment(\.maxGlassOverDesktop, true)   // the frame sits right on the desktop

    let shown = app.rightPanel.showing && !app.rightPanel.showHover
    let open = openGeometry(geo, size: size, shown: shown)

    // Content layer. The main card's levitation shadow, under it and cut out by both cards (none edge to edge: radius 0);
    // the side card's is in its host (`SideCardHost`).
    ShellCardShadows(geo: geo, openSideCard: open?.sideCard, sideMotion: sideMotion)
    // Each card's typing halo is cut out over the other card only when they sit side by side (docked split). A side card
    // over the main one (hover mode, `rightPanelOverlay`) would cut away nearly all of a halo; there, a glow may fall on
    // the other card as its levitation shadow does.
    let sideBySide = geo.sideCard.map { !$0.intersects(geo.mainCard) } ?? false
    PaneCard(pane: .main, card: geo.mainCard, band: geo.toolbarBand, content: geo.mainContent, cornerRadius: geo.cornerRadius,
             neighbour: sideBySide ? geo.sideCard : nil)
      .dewToolTipUnderPanel()
    // The side card (a page, a side view, the kept cheat sheet) in a host of its own over the window: ⌘→ slides it in
    // from past the window's right edge and out again on Core Animation, beside the main card (`SideCardHost`). It's
    // always there, so the kept cheat sheet's views never leave the window either.
    let place = open.flatMap { open in
      open.sideCard.flatMap { card in
        open.sideContent.map {
          SideCardPlace(card: card, content: $0, band: open.toolbarBand, cornerRadius: geo.cornerRadius, mainCard: open.mainCard,
                        peekShown: ModalLayer.peekShown(app))
        }
      }
    }
    SideCardHost(shown: shown, place: place, shadow: open.flatMap { SideCardShadow(app, open: $0) },
                 edgeGap: ShellGeometry.handleColumn + (geo.cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0),
                 windowSize: size, cardsMaxX: geo.cardsMaxX, app: app, motion: sideMotion, keptSide: keptSide)
      .frame(width: size.width, height: size.height)
    // Hover mode (a main page dragged with the panel closed): the drop target over the main card in a card of its own, on
    // this path as before (its own rect and fade, no slide); a kept cheat sheet stays as it is meanwhile.
    if app.rightPanel.showHover, let card = geo.sideCard, let content = geo.sideContent {
      SidePaneCard(card: card, band: geo.toolbarBand, content: content, cornerRadius: geo.cornerRadius, isOverlay: true)
        .dewToolTipUnderPanel()
        .transition(.opacity)
    }
    // A page dragged (by its title in the top bar or its row) with the split screen open: the other pane's card takes it.
    PaneDropTarget(toSide: false, card: geo.mainCard, cornerRadius: geo.cornerRadius)
    if let place { PaneDropTarget(toSide: true, card: place.card, cornerRadius: geo.cornerRadius) }
    // Override key dim over each web area; hit-testing stays inside `OverrideDimView` so holding
    // or releasing the override key doesn't re-evaluate `RootView.body`.
    if app.isActiveWindow, let env = app.commandSystem?.env {
      OverrideDimView(env: env, area: .main, cornerRadius: geo.cornerRadius)
        .placed(in: geo.mainHole)
      if let sideHole = geo.sideHole {
        OverrideDimView(env: env, area: .side, sideMotion: sideMotion, cornerRadius: geo.cornerRadius)
          .placed(in: sideHole)
      }
    }

    // Chrome layer. The top bar strip is always there: hiding the top bar hides its URL row only; the stoplights /
    // sidebar header stay over a visible docked sidebar (`ShellGeometry`, `TopBarView`). The URL row sits on the cards'
    // toolbar bands, which also cover the page's top while a floating top bar is revealed.
    TopBarView(layout: TopBarLayout(geometry: geo))
      .frame(width: geo.topBar.width, height: geo.topBar.height)
      .offset(y: geo.topBar.minY)
      // The floating sidebar shows over it: no tooltip of its buttons through the panel.
      .dewToolTipUnderPanel()
    // An agent's glow round each card it acts on, top bar included, and its marker label on the card's top edge, over the
    // row it sits in.
    AgentEdgeGlows(geometry: geo)
    AgentEdgeLabels(geometry: geo)
    SplitHandleView(frame: geo.handle, gutterWidth: ShellGeometry.handleColumn)
    // Docked on the frame, or floating as a panel over the page card and the rest of the chrome; hidden past the window's
    // edge, never removed, so showing it moves everything in it as one (`SidebarContainer`).
    SidebarContainer(layout: SidebarLayout(geometry: geo))
    if geo.input.sidebarDocked && geo.input.sidebarVisible {
      SidebarResizeDivider(x: geo.input.sidebarOnRight ? geo.sidebar.minX : geo.sidebar.maxX, onRight: geo.input.sidebarOnRight,
                           top: geo.topBar.maxY, height: size.height - geo.topBar.maxY)
    }

    // "Customize Buttons" (`ButtonEditing`): the pages, dimmed, don't take clicks, and the panel hangs from the top
    // bar, centred on the main card.
    if app.buttonEditing.isEditing {
      ButtonEditingShield().placed(in: geo.mainHole)
      if let sideHole = geo.sideHole { SideLanded(motion: sideMotion) { ButtonEditingShield().placed(in: sideHole) } }
      // Centred on the main card, kept inside the window (a narrow one with the sidebar shown has the card off centre).
      let panelWidth = min(ButtonEditorPanel.width, size.width - 16)
      let panelMid = min(max(geo.mainCard.midX, panelWidth / 2 + 8), size.width - panelWidth / 2 - 8)
      ButtonEditorPanel(width: panelWidth)
        .padding(.top, geo.topBar.maxY)
        .frame(width: size.width, height: size.height, alignment: .top)
        .offset(x: panelMid - size.width / 2)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // Overlays
    SidebarDragOverlay(geometry: geo)
    if !geo.input.sidebarVisible {
      WorkspaceSwitcherHUD()
        .frame(width: size.width, height: size.height)
    }
    // A bar's button being dragged while customizing, over everything.
    if app.buttonEditing.isEditing {
      ButtonDragPreview()
        .frame(width: size.width, height: size.height)
    }
  }

  /// The shell laid out with the right panel open, where the side card rests (`SideCardHost`): this one while it's open,
  /// else at the panel's width; nil when it can't open.
  private func openGeometry(_ geo: ShellGeometry, size: CGSize, shown: Bool) -> ShellGeometry? {
    if shown, geo.sideCard != nil {
      if SidePaneCard.keepsClosed(app) { keptSide.kept = true }
      return geo
    }
    let width = app.rightPanel.openWidth
    guard width > 0 else { return nil }
    var open = input(size: size)
    open.rightPanelWidth = width
    open.rightPanelOverlay = false
    return ShellGeometry(open)
  }

  private func input(size: CGSize) -> ShellGeometry.Input { .shell(of: app, windowSize: size) }
}

extension RootView {
  /// Evaluations of the root's body (perf harness: a key-window change shouldn't re-render the root).
  @MainActor static var bodies = 0

  @MainActor static func noteBody() { bodies &+= 1 }
}

/// The root's animated inputs (`ShellAnimations`).
struct ShellMotionValues: Equatable {
  var sidebarVisible: Bool
  var sidebarDocked: Bool
  /// The sidebar moved to the other side of the window (Settings › General "Sidebar position").
  var sidebarOnRight: Bool
  /// The split screen's width; 0 in drag "hover mode" (the panel only overlays the main card).
  var rightWidth: CGFloat
  /// Only where the key-window fade applies (`KeyWindowDim`, or the whole root with `AppState.rootAnimationsWhole`);
  /// false everywhere else, so a key change animates nothing there.
  var isKeyWindow = false
  var showsThemePicker: Bool

  @MainActor init(geo: ShellGeometry, app: AppState) {
    sidebarVisible = geo.input.sidebarVisible
    sidebarDocked = geo.input.sidebarDocked
    sidebarOnRight = geo.input.sidebarOnRight
    rightWidth = app.rightPanel.showHover ? 0 : geo.input.rightPanelWidth
    showsThemePicker = app.showsThemePicker
  }

  /// These values with the window's key state, for a part that fades with it.
  func keyed(_ isKeyWindow: Bool) -> ShellMotionValues {
    var values = self
    values.isKeyWindow = isKeyWindow
    return values
  }
}

/// The shell's animations, in their order: a later one takes over from an earlier one when both values change at once,
/// and a focus-mode toggle keeps its own curve. Applied to the whole root before; a part applies the same set so its
/// motion keeps the same curve whichever values change together.
struct ShellAnimations: ViewModifier {
  /// nil: none (`keyWindowFade` outside the root, or with the whole-root animations).
  let values: ShellMotionValues?

  func body(content: Content) -> some View {
    if let values { animated(content, values) } else { content }
  }

  private func animated(_ content: Content, _ values: ShellMotionValues) -> some View {
    content
      // A focus-mode toggle keeps its own curve (slowSmooth) for everything it moves, though it shows or hides the
      // sidebar too: the two `.fastSnap` below used to take over whenever the sidebar was docked, so the toggle ran on
      // fastSnap then (~0.2 s, the slide over before it read) and on slowSmooth otherwise.
      .transaction { transaction in
        if transaction.isFocusModeToggle { transaction.animation = AnimationPolicy.app(.slowSmooth) }
      }
      .animationWrapper(.fastSnap, value: values.sidebarVisible)
      // Docking a shown floating sidebar on its own too (a small window widened back: `LayoutState.isSmallWindow`): the
      // page card makes room, and the stoplights move from the card's inset to the docked column's.
      .animationWrapper(.fastSnap, value: values.sidebarDocked)
      .animationWrapper(.fastSnap, value: values.sidebarOnRight)
      // The split-screen width animates when the panel really opens/closes; in drag "hover mode" the panel only
      // overlays the main card and the drop target fades in/out on its own (0.2 s).
      .animationWrapper(.fastSnap, value: values.rightWidth)
      .animationWrapper(.easeInOut(duration: 0.2), value: values.isKeyWindow)
      .animationWrapper(.fastSnap, value: values.showsThemePicker)
  }
}

/// The dim over a window that isn't key, fading in and out on the root's 0.2 s curve (`keyWindowFade`).
private struct KeyWindowDim: View {
  @Environment(AppState.self) private var app

  var body: some View {
    ZStack {
      if app.showsInactiveDim {
        Color(white: 0.37).opacity(0.12)
      }
    }
    .allowsHitTesting(false)
    .keyWindowFade()
  }
}

extension EnvironmentValues {
  /// The root's animated inputs (`ShellAnimations`) for the parts that fade with the window's key state themselves
  /// (`keyWindowFade`); nil with the old whole-root animations (`AppState.rootAnimationsWhole`), where the root does it.
  @Entry var shellMotion: ShellMotionValues? = nil
}

extension View {
  /// A part that changes with the window's key state (the dim, the custom stoplights) fades on the root's 0.2 s curve
  /// itself: the root no longer reads the key state, so its animations no longer carry that change. The shell's other
  /// animations are applied here again in the root's order, so a key change together with another value (a sidebar peek
  /// ending as the window loses the keyboard) still takes that value's curve, as on the root. Nothing outside the root.
  func keyWindowFade() -> some View { modifier(KeyWindowFade()) }
}

private struct KeyWindowFade: ViewModifier {
  @Environment(AppState.self) private var app
  @Environment(\.shellMotion) private var motion

  func body(content: Content) -> some View {
    content.modifier(ShellAnimations(values: motion?.keyed(app.isKeyWindow)))
  }
}

/// What a shell motion changes (`RootView`'s animated inputs): sidebar shown / docked, the split screen's width, focus
/// mode, the top bar shown.
private struct ShellMotionKey: Equatable {
  var sidebarVisible: Bool
  var sidebarDocked: Bool
  var rightWidth: CGFloat
  var topBarVisible: Bool
  var focus: Bool

  init(geo: ShellGeometry, focus: Bool, overlay: Bool) {
    sidebarVisible = geo.input.sidebarVisible
    sidebarDocked = geo.input.sidebarDocked
    rightWidth = overlay ? 0 : geo.input.rightPanelWidth
    topBarVisible = geo.input.topBarVisible
    self.focus = focus
  }
}

/// What decides whether the floating sidebar covers the pages (`AppState.updateMouseShield`).
private struct SidebarShieldKey: Equatable {
  var shown: Bool
  var floating: Bool
}

/// The main card's levitation shadow layer (cut out by the side card too, whose own shadow lives in `SideCardHost`):
/// renders the pre-rendered 9-slice shadow in a native Core Animation `CardLevitationShadowCanvasView` (no full-window
/// SwiftUI `.compositingGroup()` `.destinationOut` offscreen pass on shell animations). Zero-draw
/// `CardShadowFrameTracker` probes follow SwiftUI's animated `geo.mainCard` / `geo.sideCard` frames during
/// `1.01`/`1.08`/`1.09`/`1.10`, while Peek cut-back (`peek`) animates purely on Core Animation's `PeekSpring` (`0`
/// SwiftUI root layout passes during Peek open/close).
private struct ShellCardShadows: View {
  let geo: ShellGeometry
  let openSideCard: CGRect?
  let sideMotion: SideCardMotion
  @Environment(AppState.self) private var app
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @State private var coordinator = ShellCardShadowCoordinator()

  var body: some View {
    let peek = ModalLayer.peekShown(app)
    let main = PaneCard.shadowCard(card: geo.mainCard, cornerRadius: geo.cornerRadius)
    let side = geo.sideCard.flatMap { SidePaneCard.shadowCard(app, card: $0, cornerRadius: geo.cornerRadius) }
    let slidingSide = side ?? (sideMotion.present ? openSideCard.map { card in
      (sideMotion.drawn?.showsPage ?? PaneToolbarTint.sideShowsPage(app))
        ? PaneCard.shadowCard(card: card, cornerRadius: geo.cornerRadius)
        : CardLevitationShadow.Card(rect: card, cornerRadius: geo.cornerRadius)
    } : nil)
    let sideShrinks = side != nil && PaneToolbarTint.sideShowsPage(app)
    ZStack(alignment: .topLeading) {
      ShellCardShadowCanvas(
        coordinator: coordinator,
        sideMotion: sideMotion,
        mainCard: main,
        sideCard: side,
        slidingSideCard: slidingSide,
        style: WindowCorners.style,
        dark: colorScheme == .dark,
        scale: displayScale,
        peekInset: peek ? ShellGeometry.margin : 0,
        sideShrinksWithPeek: sideShrinks)
      CardShadowFrameTracker(coordinator: coordinator)
        .frame(width: max(0, main.rect.width), height: max(0, main.rect.height))
        .offset(x: main.rect.minX, y: main.rect.minY)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }
}

@MainActor
private final class ShellCardShadowCoordinator {
  weak var canvas: CardLevitationShadowCanvasView?
  weak var mainProbe: CardShadowProbeNSView?
  weak var sideMotion: SideCardMotion?

  var mainCard: CardLevitationShadow.Card?
  var sideCard: CardLevitationShadow.Card?
  /// Live resting side card from `RootView.openGeometry`, kept current across window resizes while `SideCardHost`
  /// slides out (`sideCard == nil && sideMotion.phase != .hidden`).
  var slidingSideCard: CardLevitationShadow.Card?
  var style: RoundedCornerStyle = WindowCorners.style
  var dark = false
  var scale: CGFloat = 2
  var peekInset: CGFloat = 0
  var sideShrinksWithPeek = false

  func syncFromSwiftUI(sideMotion: SideCardMotion, mainCard: CardLevitationShadow.Card,
                       sideCard: CardLevitationShadow.Card?, slidingSideCard: CardLevitationShadow.Card?,
                       style: RoundedCornerStyle, dark: Bool, scale: CGFloat, peekInset: CGFloat,
                       sideShrinksWithPeek: Bool) {
    if self.sideMotion !== sideMotion {
      self.sideMotion?.onSlideChange = nil
      self.sideMotion = sideMotion
      sideMotion.onSlideChange = { [weak self] in self?.probeGeometryChanged() }
    }
    self.mainCard = mainCard
    self.sideCard = sideCard
    self.slidingSideCard = slidingSideCard
    self.style = style
    self.dark = dark
    self.scale = scale
    self.peekInset = peekInset
    self.sideShrinksWithPeek = sideShrinksWithPeek
    push(allowPeekSpring: true)
  }

  func probeGeometryChanged() {
    push(allowPeekSpring: false)
  }

  private func liveRect(for probe: CardShadowProbeNSView?, fallback: CGRect) -> CGRect {
    guard let canvas, let probe, probe.window != nil, canvas.window === probe.window,
          probe.bounds.width > 0, probe.bounds.height > 0 else { return fallback }
    return canvas.convert(probe.bounds, from: probe)
  }

  private func push(allowPeekSpring: Bool) {
    guard let canvas, var main = mainCard else { return }
    let mainTarget = main.rect
    let mainLive = liveRect(for: mainProbe, fallback: mainTarget)
    main.rect = mainLive
    let cards = [main]
    var cutouts: [CardLevitationShadow.Card] = []
    let dockedSide: CardLevitationShadow.Card? = {
      if let side = sideCard {
        return mainTarget.intersects(side.rect) ? nil : side
      }
      if let phase = sideMotion?.phase, phase != .hidden {
        return slidingSideCard
      }
      return nil
    }()
    if var side = dockedSide {
      // Match `SideCardHostView`'s exact horizontal slide translation (`slideTranslation`, written in the same Core
      // Animation transaction and cleared via `onSlideChange` when `.hidden`) and `mainLive`'s vertical delta.
      let dy = mainLive.minY - mainTarget.minY
      let dh = mainLive.height - mainTarget.height
      let tx = sideMotion?.hostView?.slideTranslation ?? 0
      side.rect = CGRect(x: side.rect.minX + tx, y: side.rect.minY + dy,
                         width: side.rect.width, height: max(0, side.rect.height + dh))
      if canvas.bounds.isEmpty || side.rect.minX < canvas.bounds.maxX {
        cutouts.append(side)
      }
    }
    let spring: ((String, Any?, Any) -> CASpringAnimation)? =
      allowPeekSpring && AnimationPolicy.app.enabled ? { PeekSpring.animation($0, from: $1, to: $2) } : nil
    canvas.update(cards: cards, cutouts: cutouts, style: style, dark: dark, scale: scale, peekInset: peekInset,
                  sideShrinksWithPeek: sideShrinksWithPeek, springFactory: spring)
  }
}

private struct ShellCardShadowCanvas: NSViewRepresentable {
  let coordinator: ShellCardShadowCoordinator
  let sideMotion: SideCardMotion
  let mainCard: CardLevitationShadow.Card
  let sideCard: CardLevitationShadow.Card?
  let slidingSideCard: CardLevitationShadow.Card?
  let style: RoundedCornerStyle
  let dark: Bool
  let scale: CGFloat
  let peekInset: CGFloat
  let sideShrinksWithPeek: Bool

  func makeNSView(context: Context) -> CardLevitationShadowCanvasView {
    let view = CardLevitationShadowCanvasView()
    view.onBoundsChange = { [weak coordinator] in coordinator?.probeGeometryChanged() }
    coordinator.canvas = view
    return view
  }

  func updateNSView(_ view: CardLevitationShadowCanvasView, context: Context) {
    view.onBoundsChange = { [weak coordinator] in coordinator?.probeGeometryChanged() }
    coordinator.canvas = view
    coordinator.syncFromSwiftUI(sideMotion: sideMotion, mainCard: mainCard, sideCard: sideCard,
                                slidingSideCard: slidingSideCard, style: style, dark: dark, scale: scale,
                                peekInset: peekInset, sideShrinksWithPeek: sideShrinksWithPeek)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: CardLevitationShadowCanvasView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

private struct CardShadowFrameTracker: NSViewRepresentable {
  let coordinator: ShellCardShadowCoordinator

  func makeNSView(context: Context) -> CardShadowProbeNSView {
    let view = CardShadowProbeNSView()
    bind(view)
    return view
  }

  func updateNSView(_ view: CardShadowProbeNSView, context: Context) {
    bind(view)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: CardShadowProbeNSView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  static func dismantleNSView(_ view: CardShadowProbeNSView, coordinator: ()) {
    view.stopObserving()
  }

  private func bind(_ view: CardShadowProbeNSView) {
    coordinator.mainProbe = view
    view.onChange = { [weak coordinator] in coordinator?.probeGeometryChanged() }
  }
}

private final class CardShadowProbeNSView: NSView {
  var onChange: (() -> Void)?
  nonisolated(unsafe) private var superviewObserver: NSObjectProtocol?
  private var lastReportedSuperFrame: NSRect = .null
  private var lastReportedSelfFrame: NSRect = .null

  override init(frame: NSRect) {
    super.init(frame: frame)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    if let superviewObserver { NotificationCenter.default.removeObserver(superviewObserver) }
  }

  func stopObserving() {
    onChange = nil
    if let superviewObserver {
      NotificationCenter.default.removeObserver(superviewObserver)
      self.superviewObserver = nil
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
  override func accessibilityChildren() -> [Any]? { [] }

  private func notifyIfChanged() {
    let superFrame = superview?.frame ?? .null
    guard superFrame != lastReportedSuperFrame || frame != lastReportedSelfFrame else { return }
    lastReportedSuperFrame = superFrame
    lastReportedSelfFrame = frame
    onChange?()
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    lastReportedSuperFrame = .null
    lastReportedSelfFrame = .null
    if let superviewObserver {
      NotificationCenter.default.removeObserver(superviewObserver)
      self.superviewObserver = nil
    }
    // SwiftUI animates `.offset(x:y:)` on the representable's `PlatformViewHost` superview rather than mutating this
    // view's own `frame.origin`; observing the superview's frame captures pure-origin moves (e.g. `topBarShift`).
    if let superview {
      superview.postsFrameChangedNotifications = true
      superviewObserver = NotificationCenter.default.addObserver(
        forName: NSView.frameDidChangeNotification, object: superview, queue: nil) { [weak self] _ in
        MainActor.assumeIsolated { self?.notifyIfChanged() }
      }
    }
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let changed = frame.origin != newOrigin
    super.setFrameOrigin(newOrigin)
    if changed { notifyIfChanged() }
  }

  override func setFrameSize(_ newSize: NSSize) {
    let changed = frame.size != newSize
    super.setFrameSize(newSize)
    if changed { notifyIfChanged() }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    lastReportedSuperFrame = .null
    lastReportedSelfFrame = .null
    notifyIfChanged()
  }
}

/// Side-effect observers for window title, mouse shield, sign-in gate, and HTML fullscreen: isolated in a `ViewModifier`
/// so workspace switches, modal changes, and renames do not re-evaluate `RootView.body`.
private struct RootSideEffects: ViewModifier {
  let app: AppState

  func body(content: Content) -> some View {
    content
      .onChange(of: app.backend?.account.isSignedIn) { _, _ in
        if app.enforcesAccountGate {
          // The command modals are the active window's (every window runs this).
          if app.isActiveWindow { app.commandSystem?.env.modals.dismiss() }
          app.cards.dismissAllInWindow()
          if app.requiresSignIn {
            for tab in app.effects.miniWindowTabs { app.effects.miniWindows.close(tabID: tab.id) }
          }
          app.refreshDisplayedTabs(immediately: true)
        }
      }
      .onChange(of: app.cards.windowTop?.id) { _, _ in app.updateMouseShield() }
      .onChange(of: app.buttonEditing.isEditing) { _, _ in app.updateMouseShield() }
      .onChange(of: app.currentWorkspace?.displayTitle, initial: true) { _, _ in app.updateWindowTitle() }
      .onChange(of: app.htmlFullscreenChanges) { _, _ in app.updateHTMLFullscreen() }
  }
}

/// Feeds the palette when one of its inputs changes (the displayed page's colours, the theme, the glass frame, an incognito
/// workspace).
private struct PaletteInputs: ViewModifier {
  let app: AppState

  func body(content: Content) -> some View {
    content
      .onChange(of: app.displayedPageColors) { _, _ in app.updatePalette() }
      .onChange(of: app.paletteIncludesFaviconColor) { _, _ in app.updatePalette() }
      .onChange(of: app.preferences.colorScheme) { _, _ in app.updatePalette() }
      .onChange(of: app.preferences.customTheme) { _, _ in app.updatePalette() }
      .onChange(of: app.frameIsGlass) { _, _ in app.updatePalette() }
      .onChange(of: app.showsIncognito) { _, _ in app.updatePalette() }
  }
}

extension View {
  /// Places the view at `rect` (top-left coordinates) inside a `.topLeading` ZStack.
  func placed(in rect: CGRect) -> some View {
    frame(width: max(0, rect.width), height: max(0, rect.height)).offset(x: rect.minX, y: rect.minY)
  }
}

/// The window's light or dark look (`preferredColorScheme`): the theme's, the page's in Magic, the sign-in card's. Read
/// in this modifier's own body, so a change of it doesn't run `RootView`'s (the whole shell's): a dark-to-light page
/// colour in the middle of a load re-themed the window from the root, about 14 ms on the main thread (CEF's UI thread)
/// that held the load's end. The look reaches the window in the same update as before.
/// `inRoot`: the look the root read itself (`AppState.rethemeInRoot`, or while the intro/welcome card shows).
private struct RootColorScheme: ViewModifier {
  let app: AppState
  let inRoot: ColorScheme?

  func body(content: Content) -> some View {
    content.preferredColorScheme(inRoot ?? app.rootColorScheme)
  }
}

extension AppState {
  /// The look the main window's root asks for: the sign-in card's while the window is the card, else the palette's.
  var rootColorScheme: ColorScheme { showsWelcomeCard ? palette.signInColorScheme : palette.resolvedColorScheme }
}

/// What re-derives the panes' pages: the workspace's pages, the open applet, the split screen, the workspace.
private struct DisplayedTabsTriggers: ViewModifier {
  let app: AppState

  func body(content: Content) -> some View {
    content
      // A page switch (`AppEffects.didActivate`) has usually shown its page by now: no second refresh 100 ms later.
      .onChange(of: app.currentWorkspace?.primaryTab?.id) { _, _ in refreshUnlessShown() }
      .onChange(of: app.activeApplet?.id) { _, _ in refreshUnlessShown() }
      // The side page or side view opening or changing: shown on the next turn; a close keeps the debounce (`refreshSidePane`).
      .onChange(of: app.currentWorkspace?.secondaryTab?.id) { _, _ in app.refreshSidePane() }
      .onChange(of: app.rightPanel.showing) { _, _ in app.refreshSidePane() }
      .onChange(of: app.rightPanel.sideViewType) { _, _ in app.refreshSidePane() }
      .onChange(of: app.currentWorkspace?.id) { _, _ in app.refreshDisplayedTabs(immediately: true) }
  }

  private func refreshUnlessShown() {
    if app.displayedPrimaryTab !== app.mainPaneTab { app.refreshDisplayedTabs() }
  }
}

private struct FocusModeToggleKey: TransactionKey {
  static let defaultValue = false
}

extension Transaction {
  /// The transaction of a focus-mode toggle (`withFocusModeToggle`): its curve is kept for the whole shell (`RootView`).
  var isFocusModeToggle: Bool {
    get { self[FocusModeToggleKey.self] }
    set { self[FocusModeToggleKey.self] = newValue }
  }
}

/// Runs a focus-mode toggle in its transaction: slowSmooth (nil with animations off), marked so the root keeps it.
@MainActor @discardableResult
func withFocusModeToggle<Result>(_ body: () throws -> Result) rethrows -> Result {
  var transaction = Transaction(animation: AnimationPolicy.app(.slowSmooth))
  transaction.isFocusModeToggle = true
  return try withTransaction(transaction, body)
}

extension Palette {
  /// The sign-in and setup card's appearance: the theme's when it's Light or Dark, else the Mac's (there's no page for
  /// Magic to take one from). Setup's Look changes it as it's picked.
  var signInColorScheme: ColorScheme {
    switch setting {
    case .light: return .light
    case .dark: return .dark
    case .system, .magic: return systemIsDark ? .dark : .light
    case .custom: return customTheme.appearance.isDark(systemIsDark: systemIsDark) ? .dark : .light
    }
  }
}
