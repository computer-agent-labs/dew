import AppKit
import DewCore
import SwiftUI

/// Invisible 0-width divider at the sidebar's trailing edge with an 8 pt hit area:
/// hover (50 ms) shows a pill under the pointer, neutral, + resize cursor; dragging turns it accent, still under the
/// pointer; drag resizes live (rubber band past 350); release below 210 collapses to floating;
/// double-click toggles the sidebar.
struct SidebarResizeDivider: View {
  /// Its hit area (`ShellGeometry.sidebarResizeEdge`): across the column's inner edge on the left, inside the column's
  /// gap on the right.
  let edge: CGRect
  /// Rows it leaves to the split screen's handle (window y), if they meet.
  var gap: ClosedRange<CGFloat>?
  /// The sidebar is on the right: the divider is its leading edge, and dragging left widens it.
  var onRight = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var showPill = false
  @State private var dragStartWidth: CGFloat?
  @State private var hoverTask: Task<Void, Never>?
  /// The pointer's y in the hit area, hovering or dragging: the pill is centred on it.
  @State private var pointerY: CGFloat?

  /// A pill under the pointer, a little bolder than the split handle's (`SplitHandleView`, 4×40): 6×44 with round ends,
  /// with a soft shadow; `hoverFill` on hover, accent while dragging. Its right edge is on the page
  /// card's edge, the middle of the 8 pt hit area, so the card covers none of it (it reaches 2 pt past the hit area onto
  /// the sidebar); its centre is clamped so the pill (scaled up while dragging) stays inside the divider.
  private static let pillWidth: CGFloat = 6
  private static let pillHeight: CGFloat = 44
  private static let dragScale: CGFloat = 1.1

  /// On hover: a step well past the sidebar's colour in dark (`highlighted(.extreme)`, light grey on any dark theme);
  /// in light a neutral grey, as `highlighted` there darkens the theme's tint into a colour near the accent's.
  private var hoverFill: Color { .dynamic(light: .black.opacity(0.3), dark: palette.background.highlighted(.extreme)) }

  var body: some View {
    let dragging = dragStartWidth != nil
    let half = Self.pillHeight * Self.dragScale / 2
    let y = pillY(half: half)
    ZStack {
      RoundedRectangle(cornerRadius: Self.pillWidth / 2)
        .fill(dragging ? palette.accent : hoverFill)
        .frame(width: Self.pillWidth, height: Self.pillHeight)
        .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
        .background {
          if showPill || dragging {
            Color.clear.e2eFrame(dragging ? "sidebar.dividerPill.dragging" : "sidebar.dividerPill")
          }
        }
        .scaleEffect(y: dragging ? Self.dragScale : 0.99)
        .opacity(dragging || showPill ? 1 : 0)
        .animationWrapper(.interactiveSpring(), value: dragging)
        // On the right the card is left of the hit area (the column's gap): the pill's left edge on the card's edge.
        .position(x: onRight ? Self.pillWidth / 2 : 4 - Self.pillWidth / 2, y: y)
    }
    .frame(width: edge.width, height: edge.height)
    .e2eFrame("sidebar.divider")
    .contentShape(SidebarResizeHitShape(gap: localGap))
    .dewPointerStyle(.frameResize(position: onRight ? .leading : .trailing))
    // Pointer action: sidebar-resize
    .onContinuousHover(coordinateSpace: .local) { phase in
      switch phase {
      case .active(let location):
        pointerY = location.y
        guard !showPill, hoverTask == nil else { return }
        hoverTask = Task { @MainActor in
          do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
          hoverTask = nil
          withAppAnimation(.easeIn(duration: 0.2)) { showPill = true }
        }
      case .ended:
        hoverTask?.cancel()
        hoverTask = nil
        withAppAnimation(.easeIn(duration: 0.1)) { showPill = false }
      }
    }
    .gesture(
      // Pointer action: sidebar-resize
      DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .onChanged { value in
          let start = dragStartWidth ?? app.layout.savedLeftPanelWidth
          if dragStartWidth == nil { dragStartWidth = start }
          app.sidebar.liveResizeWidth = LayoutState.rubberBandedWidth(start + widening(value.translation.width))
        }
        .onEnded { value in
          let start = dragStartWidth ?? app.layout.savedLeftPanelWidth
          dragStartWidth = nil
          // The live width goes in the same animation, so the sidebar settles (or closes) from where it was let go,
          // not from its width before the drag.
          withAppAnimation(.interactiveSpring(dampingFraction: 0.5)) {
            app.sidebar.liveResizeWidth = nil
            app.layout.leftPanelWidth = min(Metrics.sidebarMaxWidth, start + widening(value.translation.width))
          }
        }
    )
    // While dragging the pill stays under the pointer (no hover comes during a drag): a gesture of its own, beside the
    // resize's (an inner gesture would win over it).
    .simultaneousGesture(
      // Pointer action: sidebar-resize
      DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { pointerY = $0.location.y }
    )
    // Pointer action: sidebar-resize
    .simultaneousGesture(TapGesture(count: 2).onEnded {
      withAppAnimation(.fastSnap) { app.layout.showLeftPanel.toggle() }
    })
    .offset(x: edge.minX, y: edge.minY)
  }

  /// The pill's centre: on the pointer, inside the divider, and never across the split screen's handle where it waits in
  /// the same gap (it goes to the side of it the pointer is on).
  private func pillY(half: CGFloat) -> CGFloat {
    let height = edge.height
    let y = min(max(pointerY ?? height / 2, half), max(half, height - half))
    guard let gap = localGap, y > gap.lowerBound - half, y < gap.upperBound + half else { return y }
    return y < (gap.lowerBound + gap.upperBound) / 2 ? gap.lowerBound - half : gap.upperBound + half
  }

  /// `gap` in the divider's own y.
  private var localGap: ClosedRange<CGFloat>? { gap.map { ($0.lowerBound - edge.minY)...($0.upperBound - edge.minY) } }

  /// How much a drag `dx` to the right widens the sidebar: as much on the left, as much narrower on the right.
  private func widening(_ dx: CGFloat) -> CGFloat { onRight ? -dx : dx }
}

/// The resize edge's hit area: all of it, but the rows `gap` (its own y) it leaves to the split screen's handle.
private struct SidebarResizeHitShape: Shape {
  let gap: ClosedRange<CGFloat>?

  func path(in rect: CGRect) -> Path {
    guard let gap else { return Path(rect) }
    var path = Path()
    path.addRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, gap.lowerBound - rect.minY)))
    path.addRect(CGRect(x: rect.minX, y: gap.upperBound, width: rect.width, height: max(0, rect.maxY - gap.upperBound)))
    return path
  }
}

/// Split-screen handle: 4×40 pill r5, `background.highlighted(.medium)` → accent on hover/drag, visible even when
/// the panel is closed. Drag resizes (open by dragging left), double-click toggles.
struct SplitHandleView: View {
  let frame: CGRect
  let gutterWidth: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovering = false
  @State private var dragStart: CGFloat?
  /// Whether this press has moved past `clickSlop`: from then on the panel follows the pointer, back inside it too.
  @State private var dragMoved = false
  /// How far a press may move and still be a click (a trackpad click can drift a point or two).
  private static let clickSlop: CGFloat = 3

  var body: some View {
    RoundedRectangle(cornerRadius: 5)
      .fill(hovering || dragStart != nil ? palette.accent : palette.background.highlighted(.medium))
      .frame(width: 4, height: 40)
      .scaleEffect(y: hovering || dragStart != nil ? 1.15 : 0.99)
      .opacity(dragStart != nil ? 0.7 : 1)
      .frame(width: gutterWidth, height: 80)
      .contentShape(Rectangle())
      // Pointer action: split-resize
      .onHover { hovering = $0 }
      .dewPointerStyle(.frameResize(position: .leading))
      .gesture(
        // Pointer action: split-resize
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
          .onChanged { value in
            let start = dragStart ?? (app.rightPanel.showing ? app.rightPanel.width : 0)
            if dragStart == nil { dragStart = start }
            // A press, or a click that drifts a point or two, sets no width: it would save the width the window fitted
            // the panel to as the one chosen (`RightPanelState.fitToWindow` gives the chosen one back in a wider window).
            if !dragMoved {
              guard abs(value.translation.width) >= Self.clickSlop else { return }
              dragMoved = true
            }
            app.rightPanel.dividerDragging = true
            // The panel follows the pointer: `RootView` animates width changes, and a spring on every drag event re-laid
            // out the window and resized both pages on each of its frames (~1 s of layout for a 0.4 s drag, real pages).
            var direct = Transaction()
            direct.disablesAnimations = true
            withTransaction(direct) {
              app.rightPanel.width = app.rightPanel.rubberBandedWidth(start - value.translation.width)
            }
          }
          .onEnded { _ in
            dragStart = nil
            dragMoved = false
            app.rightPanel.dividerDragging = false
            withAppAnimation(.interactiveSpring(dampingFraction: 0.5)) {
              if app.rightPanel.width < Metrics.rightPanelMinWidth { app.rightPanel.showing = false }
            }
            app.refreshDisplayedTabs()
          }
      )
      // A drag cut off without its end (the handle left the view mid-drag): it ends here, so the panel's width is saved
      // (`RightPanelState` holds what a drag would save until it ends).
      .onDisappear {
        guard dragStart != nil else { return }
        dragStart = nil
        dragMoved = false
        app.rightPanel.dividerDragging = false
      }
      // Pointer action: split-resize
      .simultaneousGesture(TapGesture(count: 2).onEnded {
        // Not in an animated transaction, as ⌘→ (`AppState.toggleSplitScreen`): the root's width animation moves it.
        app.rightPanel.toggleShowing()
        app.refreshDisplayedTabs()
      })
      .animationWrapper(.interactiveSpring(), value: hovering)
      .offset(x: frame.minX - (gutterWidth - 4) / 2, y: frame.minY - 20)
  }
}

/// Drop targets over the side area while dragging a main tab ("hover mode"). Visual only: the drop
/// frame is registered by `SplitScreenDropTargetOverlay`.
struct SplitScreenDropTargets: View {
  var cornerRadius: CGFloat = 0
  /// The side's target (a main page sent to the split screen), or the main card's (a side page sent to Main,
  /// `PaneDropTarget`).
  var toSide = true
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let hovered = app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: toSide)
    ZStack {
      if LiquidGlass.isAvailable {
        PanelGlass(cornerRadius: cornerRadius)
      } else {
        VisualEffectBackground()
      }
      (hovered ? palette.accentAlt.opacity(0.3) : palette.accentAlt.opacity(0.1))
      Image(systemName: toSide ? "rectangle.righthalf.inset.fill.arrow.right" : "rectangle.lefthalf.inset.fill.arrow.left")
        .font(.system(size: 30, weight: .medium))
        .foregroundStyle(hovered ? (toSide ? Color.accentSide : Color.accentMain) : Color.secondary.opacity(0.4))
        .padding(15)
    }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .allowsHitTesting(false)
  }
}

/// The hover-mode drop target in its own hosting view, faded in and out (0.2 s ease-in-out, the old
/// `TabDropDestination` transition) by Core Animation: a SwiftUI opacity transition re-rendered the window's root view
/// on every frame of both fades, i.e. at every drag start and drop. Registers the drop frame for the drag engine.
struct SplitScreenDropTargetOverlay: View {
  let cornerRadius: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    FadingDropTargetHost(content: AnyView(SplitScreenDropTargets(cornerRadius: cornerRadius).environment(app).environment(palette)), cornerRadius: cornerRadius)
      .background(GeometryReader { g in
        Color.clear.onAppear { app.sidebar.dropFrames.splitScreen = g.frame(in: .global) }
          .onChange(of: g.frame(in: .global)) { _, f in app.sidebar.dropFrames.splitScreen = f }
      })
      .onDisappear { app.sidebar.dropFrames.splitScreen = nil }
  }
}

/// A pane's card as a drop target while the split screen is open and a page of the other pane is dragged (by its title in
/// the top bar, `DragController.beginAddressDrag`, or its row): over the main card a side page goes to Main (⇧←), over
/// the side card a main page goes to the split screen (⇧→). The card blurs under glass, as the drop area of a closed
/// split screen does (2026-11-25), with an arrow toward its pane. Its own view, so the drag's start and end run
/// only this body, not the root's. Registers the drop frame for the drag engine.
struct PaneDropTarget: View {
  /// The side card (a main page dragged), or the main card (a side page dragged).
  let toSide: Bool
  let card: CGRect
  let cornerRadius: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    if let tab = app.sidebar.tabDrag?.draggingTab, app.sidebar.appletDrag == nil, tab.displayInSideView != toSide,
       DragController.otherPaneTakes(tab, app: app) {
      FadingDropTargetHost(content: AnyView(SplitScreenDropTargets(cornerRadius: cornerRadius, toSide: toSide).environment(app).environment(palette)),
                           cornerRadius: cornerRadius)
        .frame(width: max(0, card.width), height: max(0, card.height))
        .background(GeometryReader { g in
          Color.clear.onAppear { register(g.frame(in: .global)) }
            .onChange(of: g.frame(in: .global)) { _, f in register(f) }
        })
        .onDisappear { register(nil) }
        .offset(x: card.minX, y: card.minY)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
  }

  private func register(_ frame: CGRect?) {
    if toSide { app.sidebar.dropFrames.sideCard = frame } else { app.sidebar.dropFrames.mainCard = frame }
  }
}

private struct FadingDropTargetHost: NSViewRepresentable {
  let content: AnyView
  let cornerRadius: CGFloat
  func makeNSView(context: Context) -> FadingDropTargetView { FadingDropTargetView(content: content) }
  func updateNSView(_ view: FadingDropTargetView, context: Context) { view.update(content, cornerRadius: cornerRadius) }
  static func dismantleNSView(_ view: FadingDropTargetView, coordinator: ()) { view.fadeOutAndRemove() }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: FadingDropTargetView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// Never takes clicks or hover (the drop target is hit-tested by frame in the drag engine).
private final class PassiveHostingView: NSHostingView<AnyView> {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class FadingDropTargetView: NSView {
  private let content: PassiveHostingView
  private var fadedIn = false
  private static let duration: CFTimeInterval = 0.2

  init(content root: AnyView) {
    content = PassiveHostingView(rootView: root)
    super.init(frame: .zero)
    wantsLayer = true
    content.sizingOptions = []
    content.safeAreaRegions = []
    content.wantsLayer = true
    content.layer?.masksToBounds = true
    content.layer?.cornerCurve = WindowCorners.layerCurve
    content.autoresizingMask = [.width, .height]
    addSubview(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func update(_ root: AnyView, cornerRadius: CGFloat) {
    content.rootView = root
    content.layer?.cornerRadius = cornerRadius
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    if content.superview === self { content.frame = bounds }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil, !fadedIn, content.superview === self else { return }
    fadedIn = true
    Self.fade(content.layer, from: 0, to: 1)
  }

  /// SwiftUI removes this view when hover mode ends: the content moves to the window's content view for its fade-out.
  func fadeOutAndRemove() {
    guard let host = window?.contentView, content.superview === self else { content.removeFromSuperview(); return }
    let frame = convert(bounds, to: host)
    content.removeFromSuperview()
    content.autoresizingMask = []
    content.frame = frame
    host.addSubview(content)
    let content = self.content
    CATransaction.begin()
    CATransaction.setCompletionBlock { MainActor.assumeIsolated { content.removeFromSuperview() } }
    Self.fade(content.layer, from: 1, to: 0)
    CATransaction.commit()
  }

  /// Fades started so far and the last one (tests check them load-independently).
  private(set) static var fadeCount = 0
  private(set) static var lastFade: (from: Float, to: Float, duration: CFTimeInterval)?

  private static func fade(_ layer: CALayer?, from: Float, to: Float) {
    guard let layer else { return }
    fadeCount += 1
    let duration = Motion.duration(duration)
    lastFade = (from, to, duration)
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = from
    fade.toValue = to
    fade.duration = duration  // motion: Motion.duration above
    fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.opacity = to
    layer.add(fade, forKey: "dew.fade")
  }
}

struct VisualEffectBackground: NSViewRepresentable {
  var material: NSVisualEffectView.Material = .fullScreenUI
  var blending: NSVisualEffectView.BlendingMode = .withinWindow
  /// Rounded corners (a mask image: SwiftUI's clip shapes don't clip a native view).
  var cornerRadius: CGFloat = 0
  // Our material (MaxGlass.swift) for the two Dew uses, `.popover` and `.fullScreenUI` (any other: the latter); the
  // lab's Apple's arm keeps the system's.
  func makeNSView(context: Context) -> NSView {
    #if DEW_MAX_GLASS_LAB   // APPLE-ARM
    guard MaxGlass.drawsOwnMaterials else { return makeSystemView() }
    #endif
    let view = MaxGlassMaterialView(material: material == .popover ? .popover : .fullScreenUI, behindWindow: blending == .behindWindow)
    view.outline = .rect(radius: cornerRadius, continuous: false)
    return view
  }
  func updateNSView(_ nsView: NSView, context: Context) {}

  #if DEW_MAX_GLASS_LAB   // APPLE-ARM
  private func makeSystemView() -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = material
    v.blendingMode = blending
    v.state = .followsWindowActiveState
    if cornerRadius > 0 { v.maskImage = Self.roundedMask(cornerRadius) }
    return v
  }
  #endif

  /// A stretchable rounded rectangle: only its corners keep their size.
  static func roundedMask(_ radius: CGFloat) -> NSImage {
    let edge = radius * 2 + 1
    let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }
}

/// Modal layer: dim backdrop + the window's current modal (Peek, Dew's own questions); a page's own cards show over the
/// page instead (`PageCards`).
struct ModalLayer: View {
  let geometry: ShellGeometry
  @Environment(AppState.self) private var app

  var body: some View {
    if let modal = app.cards.windowTop {
      ZStack {
        let size = geometry.input.windowSize
        if Self.isPeek(modal, app: app) {
          // Peek: the page behind it blurred and dimmed, only the page cards, not the sidebar. A click anywhere beside
          // it closes it. The split screen's side card has its blur in its own host, so it slides with it (`SideCardHost`).
          Color.clear
            .contentShape(Rectangle())
            // Pointer action: backdrop-click
            .onTapGesture { Self.backdropTapped(modal, in: app.modals, app: app) }
          ForEach(Array(geometry.peekBlurred.enumerated()), id: \.offset) { _, page in
            PeekBlurView(cornerRadius: geometry.cornerRadius, size: page.size)
              .frame(width: page.width, height: page.height)
              .position(x: page.midX, y: page.midY)
              .allowsHitTesting(false)
          }
        } else {
          Color(white: 0.6).opacity(0.3).blendMode(.luminosity)
            .contentShape(Rectangle())
            // Pointer action: backdrop-click
            .onTapGesture { Self.backdropTapped(modal, in: app.modals, app: app) }
        }
        if case .popup(let handle, let sourceID) = modal, app.runtime.isPeek(handle) {
          let fromSide = app.library.tab(withID: sourceID)?.displayInSideView == true
          PeekModalContainer(handle: handle, sourceTabID: sourceID, presenter: app.modals,
                             frames: geometry.peek(over: fromSide ? geometry.sideCard ?? geometry.mainCard : geometry.mainCard))
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        } else {
          // A popup's card is centred below the top bar.
          PresentedModalView(modal: modal, presenter: app.modals, popupSize: Metrics.popupModalSize,
                             popupLimit: PresentedModalView.popupLimit(in: CGSize(
                               width: geometry.input.windowSize.width,
                               height: geometry.input.windowSize.height - Metrics.topBarHeight)))
            .offset(y: modal.isPopup ? Metrics.topBarHeight / 2 : 0)
        }
      }
      .frame(width: geometry.input.windowSize.width, height: geometry.input.windowSize.height)
      .transition(.opacity)
    }
  }

  private static func isPeek(_ modal: ModalPresenter.Modal, app: AppState) -> Bool {
    if case .popup(let handle, _) = modal { return app.runtime.isPeek(handle) }
    return false
  }

  /// A Peek is open in `app`'s window: its page cards shrink a little behind it.
  static func peekShown(_ app: AppState) -> Bool { app.cards.windowTop.map { isPeek($0, app: app) } ?? false }

  /// A click beside `presenter`'s modal (the main window's or a mini-window's): no to a prompt; a Peek closes (with
  /// Undo); a popup asks "Close pop-up?" first, Cancel re-shows the popup.
  static func backdropTapped(_ modal: ModalPresenter.Modal, in presenter: ModalPresenter, app: AppState) {
    if case .popup(let handle, _) = modal, app.runtime.isPeek(handle) {
      presenter.dismissPopup(browserID: handle.id)
      app.runtime.closePeek(handle)
      app.updateMouseShield()
    } else if case .popup(let handle, _) = modal {
      presenter.present(.confirmation(ConfirmationRequest(
        title: "Close pop-up?", message: "Are you sure you want to close this pop-up?", icon: "macwindow",
        buttons: [
          .init(title: "Yes, close pop-up", style: .main) { [weak app, weak presenter] in
            guard let app, let presenter else { return }
            presenter.remove(id: "confirm.Close pop-up?")
            app.runtime.closePopup(handle)
            presenter.dismissPopup(browserID: handle.id)
          },
          .init(title: "Cancel", style: .cancel) { [weak presenter] in presenter?.remove(id: "confirm.Close pop-up?") }
        ])))
    } else if case .passkey = modal {
      // A click beside a passkey card doesn't cancel the sign-in (a phone or a key may be mid-way): Cancel or Esc does.
      return
    } else {
      presenter.dismiss()
    }
  }
}

/// A UI-track modal's card: a prompt, or a popup (`popupSize`) under its action bar. An extension's popup window takes
/// the size it asked for (`TabRuntime.popupContentSize(of:)`), up to `popupLimit`.
struct PresentedModalView: View {
  let modal: ModalPresenter.Modal
  let presenter: ModalPresenter
  let popupSize: CGSize
  let popupLimit: CGSize
  @Environment(AppState.self) private var app

  /// The margin kept around a popup's card and its action bar.
  static let popupMargin = PopupCardMetrics.margin
  /// The smallest card an extension's popup window gets (its action bar stays over it).
  static let popupMinimum = PopupCardMetrics.minimum

  /// The most a popup's card can take in an area of `area` (its action bar above it, a margin around).
  static func popupLimit(in area: CGSize) -> CGSize {
    CGSize(width: max(popupMinimum.width, area.width - 2 * popupMargin),
           height: max(popupMinimum.height, area.height - 2 * popupMargin - PopupActionBar.height - 8))
  }

  /// A popup's card: the size an extension's window asked for, within `limit`; else `standard`.
  static func popupCardSize(requested: CGSize?, standard: CGSize, limit: CGSize) -> CGSize {
    guard let requested, requested.width > 0, requested.height > 0 else { return standard }
    return CGSize(width: min(max(requested.width, popupMinimum.width), limit.width).rounded(),
                  height: min(max(requested.height, popupMinimum.height), limit.height).rounded())
  }

  var body: some View {
    if case .popup = modal {
      // By the popup's browser: the one waiting behind keeps its card (and page) when it comes back on top. Tops
      // aligned: the card behind shows its top edge above the front one whatever their sizes.
      ZStack(alignment: .top) {
        ForEach(popupCards) { card in
          PopupModalContainer(handle: card.handle, sourceTabID: card.sourceTabID, presenter: presenter,
                              size: Self.popupCardSize(requested: app.runtime.popupContentSize(of: card.handle),
                                                       standard: popupSize, limit: popupLimit),
                              isBehind: card.isBehind)
        }
      }
    } else {
      PromptModalView(modal: modal, presenter: presenter)
    }
  }

  private struct PopupCard: Identifiable {
    let id: BrowserID
    let handle: any BrowserHandle
    let sourceTabID: UUID
    let isBehind: Bool
  }

  /// The popup on top and, under it, the same page's popup it covers (a sign-in popup under the window an extension
  /// opened during it, `TabRuntime.unparented`).
  private var popupCards: [PopupCard] {
    guard case .popup(let top, let sourceID) = modal else { return [] }
    let front = PopupCard(id: top.id, handle: top, sourceTabID: sourceID, isBehind: false)
    let waiting = presenter.stack.dropLast().reversed().lazy.compactMap { modal -> (any BrowserHandle)? in
      guard case .popup(let handle, let source) = modal, source == sourceID, !app.runtime.isPeek(handle) else { return nil }
      return handle
    }.first
    guard let waiting else { return [front] }
    return [PopupCard(id: waiting.id, handle: waiting, sourceTabID: sourceID, isBehind: true), front]
  }
}

/// Popup modal: a 548×548 page card (smaller in a mini-window; an extension's window at its own size) with the floating
/// action bar.
/// `isBehind`: a popup waiting under another (`PresentedModalView.popupCards`): its card shows its top edge above the
/// one in front, dimmed, without the action bar, and takes no clicks.
struct PopupModalContainer: View {
  let handle: any BrowserHandle
  let sourceTabID: UUID
  let presenter: ModalPresenter
  let size: CGSize
  var isBehind = false
  @Environment(AppState.self) private var app

  /// How far the card behind shows above the one in front.
  static let behindOffset: CGFloat = 24

  /// A page in a card over a page: rounded like the page cards.
  private var radius: CGFloat { ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius) }

  var body: some View {
    VStack(alignment: .trailing, spacing: 8) {
      if isBehind {
        Color.clear.frame(width: 1, height: PopupActionBar.height)
      } else {
        actionBar.e2eFrame("popup.actionBar")
      }
      PopupBrowserView(handle: handle, presenter: presenter, size: size, cornerRadius: radius)
        .frame(width: size.width, height: size.height)
        .overlay {
          // A certificate error: the warning over the pop-up's page, as over a page in a pane.
          if let warning = app.runtime.popupCertificateWarning(for: handle), let error = warning.error {
            PopupCertificateWarningView(handle: handle, error: error).id(error)
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: WindowCorners.style))
        // Saved logins and addresses under the pop-up's focused field (its page's coordinates, top-left), as over a
        // pane's page (`PaneCard.pageOverlays`): the pop-up is a page of its own there (`PasswordsSystem+Popups`).
        .overlay(alignment: .topLeading) {
          if !isBehind, let passwords = app.passwords, let page = passwords.popupPageID(of: handle) {
            ZStack(alignment: .topLeading) {
              passwords.suggestionsOverlay(tabID: page)
              if let autofill = passwords.autofill { autofill.suggestionsOverlay(tabID: page) }
            }
            .frame(width: size.width, height: size.height)
          }
        }
        .overlay {
          if isBehind {
            RoundedRectangle(cornerRadius: radius, style: WindowCorners.style)
              .fill(Color.black.opacity(0.22))
              .contentShape(Rectangle())
              .onTapGesture {}
              .accessibilityIdentifier("popup.waiting")
          }
        }
        .panelOverlay(showOverlay: true, cornerRadius: radius)
        .withElevation(.high)
        .e2eFrame(isBehind ? "popup.waiting.card" : "popup.card")
    }
    .offset(y: isBehind ? -Self.behindOffset : 0)
    .animationWrapper(.easeInOut(duration: 0.2), value: isBehind)
  }

  private var actionBar: some View {
    PopupActionBar(
      onDone: { app.runtime.closePopup(handle); presenter.dismissPopup(browserID: handle.id) },
      onPopOut: {
        let source = app.library.tab(withID: sourceTabID)
        presenter.dismissPopup(browserID: handle.id)
        if let tab = app.runtime.adoptPopup(handle, inSide: false, asChildOf: source) { app.effects.openMiniWindows(for: [tab]) }
      },
      onSendToSide: {
        presenter.dismissPopup(browserID: handle.id)
        app.runtime.adoptPopup(handle, inSide: true, asChildOf: nil)
      })
  }
}

/// Peek (2026-10-28): the link's page in a big card over the page it was opened from, with its
/// buttons in a column on the right, each naming its key in a tooltip: close (Undo brings it back), keep as a page (a
/// subpage), split screen, mini-window. The page blurs and dims behind it; a click there closes it. It opens like an eye
/// (as an eye blinks open): a thin slit across the middle that opens up and down to the full card,
/// with a little give at the end; the buttons slide in after it.
struct PeekModalContainer: View {
  let handle: any BrowserHandle
  let sourceTabID: UUID
  let presenter: ModalPresenter
  let frames: (card: CGRect, buttons: CGRect)
  /// Over a mini-window's page: only close and pop out (2026-11-06), and popping out leaves the main window as it
  /// was.
  var inMiniWindow = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy
  @Environment(\.sidebarShown) private var sidebarShown
  @State private var opened = false

  /// The eye's spring, in SwiftUI's terms (the card's shadow and outline, the page cards behind) and Core Animation's
  /// (the Peek's page and the blur): the same spring, so they all move together.
  static let openResponse: Double = PeekSpring.response
  static let openDamping: Double = PeekSpring.dampingFraction
  static let openSpring = Animation.spring(response: openResponse, dampingFraction: openDamping)
  /// The slit it opens from: this share of the card's width, this tall.
  static let slitWidthShare: CGFloat = 0.94
  static let slitHeight: CGFloat = 2

  var body: some View {
    let card = frames.card
    // Rounded like the page cards it's a sibling of (it was the old 8 pt card radius).
    let radius = ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius)
    let eye = opened ? card.size : CGSize(width: card.width * Self.slitWidthShare, height: Self.slitHeight)
    let fit = app.runtime.peekFind(for: handle)?.pageWidthFitFactor
    let extraHeight = fit == nil ? 0 : ShellGeometry.peekButtonSize.height + ShellGeometry.peekButtonSpacing
    ZStack(alignment: .topLeading) {
      ZStack {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
          .fill(palette.background)
          .withElevation(.high)
          .frame(width: eye.width, height: eye.height)
        PeekBrowserView(handle: handle, presenter: presenter, size: card.size, cornerRadius: radius,
                        opens: AnimationPolicy.app.enabled)
          .frame(width: card.width, height: card.height)
        // A certificate error: the warning over the Peek's page, as over a page in a pane.
        if opened, let warning = app.runtime.popupCertificateWarning(for: handle), let error = warning.error {
          PopupCertificateWarningView(handle: handle, error: error)
            .id(error)
            .frame(width: card.width, height: card.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
        // Saved logins and addresses under the Peek's focused field, as over a pop-up's page (`PopupModalContainer`):
        // its page is a page of its own there (`PasswordsSystem+Popups`).
        if let passwords = app.passwords, let page = passwords.popupPageID(of: handle) {
          ZStack(alignment: .topLeading) {
            passwords.suggestionsOverlay(tabID: page)
            if let autofill = passwords.autofill { autofill.suggestionsOverlay(tabID: page) }
          }
          .frame(width: card.width, height: card.height)
        }
        Color.clear
          .frame(width: eye.width, height: eye.height)
          .panelOverlay(showOverlay: true, cornerRadius: radius)
          .allowsHitTesting(false)
        // ⌘F: the find bar over the top of the Peek's page, as over a page in a pane.
        if let find = app.runtime.peekFind(for: handle) {
          ZStack(alignment: .top) {
            if find.isFinding {
              FindBarView(peek: handle, find: find).transition(.move(edge: .top))
            }
          }
          .frame(width: card.width, height: card.height, alignment: .top)
          .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
          .animationWrapper(FindBarView.slide, value: find.isFinding)
        }
      }
      .frame(width: card.width, height: card.height)
      .offset(x: card.minX, y: card.minY)
      // The buttons slide in after the card, run by Core Animation (`PeekButtonColumn`): a SwiftUI slide and fade
      // re-rendered them every frame on the main thread while the Peek's page loads.
      // The handle, not its id (it changes once a Peek made after its card shows gets its browser): one entrance a Peek.
      PeekButtonColumn(entrance: ObjectIdentifier(handle), environment: buttonEnvironment, count: buttonCount + (fit == nil ? 0 : 1)) {
        buttons(fit: fit)
      }
      .frame(width: frames.buttons.width + 2 * PeekButtonColumnView.overflow, height: frames.buttons.height + extraHeight + 2 * PeekButtonColumnView.overflow)
      .offset(x: frames.buttons.minX - PeekButtonColumnView.overflow, y: frames.buttons.minY - PeekButtonColumnView.overflow)
    }
    .animationWrapper(Self.openSpring, value: opened)
    .onAppear { opened = true }
  }

  private var buttonCount: Int { inMiniWindow ? 2 : 4 }

  /// What the buttons read from their surroundings, handed to their own hosting view.
  private var buttonEnvironment: PeekButtonColumnView.Surroundings {
    PeekButtonColumnView.Surroundings(app: app, palette: palette, colorScheme: colorScheme, animationPolicy: animationPolicy,
                                  sidebarShown: sidebarShown)
  }

  private func buttons(fit: Double?) -> some View {
    VStack(spacing: ShellGeometry.peekButtonSpacing) {
      button(icon: "checkmark", title: "Close Peek", id: "peek.close", keys: closeKeys, action: close)
      if !inMiniWindow {
        button(icon: "arrow.up.left.and.arrow.down.right", title: "Keep as a page", id: "peek.keep", keys: keepKeys, action: keep)
        button(icon: "rectangle.righthalf.inset.fill.arrow.right", title: "Open as side page", id: "peek.sendToSide",
               keys: keys(.sendPopupToSideView), action: sendToSide)
      }
      button(icon: "pip.exit", title: inMiniWindow ? "Pop out to a new mini-window" : "Pop out to mini-window", id: "peek.popOut",
             keys: keys(.sendPopupToMiniWindow), action: popOut)
      if let fit {
        let title = DewToolTip.pageWidthFitTitle(fit)
        button(icon: "arrow.left.and.right", title: title, id: "peek.widthFit",
               keys: app.keycaps(.zoomReset), action: { _ = handle.cancelPageWidthFit() })
          .accessibilityHint(title)
      }
    }
  }

  private func button(icon: String, title: String, id: String, keys: [String], action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 14, weight: .semibold))
        .frame(width: ShellGeometry.peekButtonSize.width, height: ShellGeometry.peekButtonSize.height)
    }
    .buttonStyle(PeekButtonStyle())
    .dewPointerStyle(.link)
    .dewToolTip([DewToolTip(title, shortcut: keys)], side: .leading)
    .accessibilityLabel(title)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }

  // MARK: Keys (the popup mapping's, as remapped; left out when they're off: single keys turned off, or a key the page
  // keeps under "Always the website", as `hintShortcut` leaves them out)

  private var store: ShortcutStore? { app.commandSystem?.env.shortcuts }
  private var classic: Bool { store?.mappingMode == .classic }

  private func keys(_ id: CommandID, preferring preferred: Shortcut? = nil) -> [String] {
    guard let store, let shortcuts = store.popupMapping[id]?.filter({ !store.isDisabled($0) && !store.isOffOverPages($0, for: id) })
    else { return [] }
    return (shortcuts.first { $0 == preferred } ?? shortcuts.first).map(store.keycaps(for:)) ?? []
  }

  /// D in Modern, ⌘W in Classic.
  private var closeKeys: [String] { classic ? keys(.closePeek) : keys(.closePopup) }
  /// ⌥→ in Modern, ⌘O in Classic.
  private var keepKeys: [String] { keys(.keepPopupAsPage, preferring: classic ? Shortcut("o", .command) : nil) }

  // MARK: Actions

  private func close() {
    presenter.dismissPopup(browserID: handle.id)
    app.runtime.closePeek(handle)
    app.updateMouseShield()
  }

  private func keep() {
    presenter.dismissPopup(browserID: handle.id)
    app.runtime.keepPeek(handle)
    app.refreshDisplayedTabs(immediately: true)
    app.updateMouseShield()
  }

  private func sendToSide() {
    presenter.dismissPopup(browserID: handle.id)
    app.runtime.adoptPopup(handle, inSide: true, asChildOf: nil)
    app.refreshDisplayedTabs(immediately: true)
    app.updateMouseShield()
  }

  private func popOut() {
    let source = app.library.tab(withID: sourceTabID)
    presenter.dismissPopup(browserID: handle.id)
    if let tab = app.runtime.adoptPopup(handle, inSide: false, asChildOf: source) {
      app.effects.openMiniWindows(for: [tab])
    }
    app.updateMouseShield()
  }
}

/// Peek's button column in a hosting view of its own, so it slides in with Core Animation: 12 pt from the left and from
/// clear, on its spring (response 0.36, damping 0.86) 0.08 s after the card starts to open, as SwiftUI's offset and
/// opacity did, but moved by the render server. It sits where the buttons end, so they take clicks there from the
/// start (as SwiftUI's did), and only on the buttons: the gaps between them are the Peek's backdrop, a click there
/// closes it. `overflow` around the column leaves room for the buttons' emboss.
struct PeekButtonColumn<Content: View>: NSViewRepresentable {
  /// The Peek it's for: a new one slides in again.
  let entrance: AnyHashable
  let environment: PeekButtonColumnView.Surroundings
  let count: Int
  @ViewBuilder let content: () -> Content

  func makeNSView(context: Context) -> PeekButtonColumnView { PeekButtonColumnView(root: root) }

  func updateNSView(_ view: PeekButtonColumnView, context: Context) {
    view.update(root, count: count, entrance: entrance)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PeekButtonColumnView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  private var root: AnyView {
    AnyView(
      content()
        .padding(PeekButtonColumnView.overflow)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(environment.app)
        .environment(environment.palette)
        .environment(\.colorScheme, environment.colorScheme)
        .environment(\.animationPolicy, environment.animationPolicy)
        .environment(\.sidebarShown, environment.sidebarShown)
        .dewToolTipsHidden(!environment.sidebarShown)
        // A modal's own controls: shown while it is up.
        .dewToolTipLayer(.modal)
        .ignoresSafeArea())
  }
}

final class PeekButtonColumnView: NSView {
  /// What the buttons read from the window's SwiftUI (a hosting view of its own doesn't inherit it).
  struct Surroundings {
    let app: AppState
    let palette: Palette
    let colorScheme: ColorScheme
    let animationPolicy: AnimationPolicy
    let sidebarShown: Bool
  }

  static let overflow: CGFloat = 8
  /// The slide: from this far left, after this long, on this spring.
  static let slide: CGFloat = -12
  static let delay: CFTimeInterval = 0.08
  static let response: Double = 0.36
  static let damping: Double = 0.86

  private static let keys = ["dew.peek.buttons.opacity", "dew.peek.buttons.transform.translation.x"]
  private let host: NSHostingView<AnyView>
  private var count = 0
  private var entrance: AnyHashable?
  private var shownEntrance: AnyHashable?

  init(root: AnyView) {
    host = NSHostingView(rootView: root)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.allowsGroupOpacity = true
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.autoresizingMask = [.width, .height]
    addSubview(host)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func update(_ root: AnyView, count: Int, entrance: AnyHashable) {
    host.rootView = root
    self.count = count
    self.entrance = entrance
    // Animations turned off while it slides in: in place at once.
    if !AnimationPolicy.app.enabled { for key in Self.keys { layer?.removeAnimation(forKey: key) } }
    slideIn()
  }

  override func layout() {
    super.layout()
    host.frame = bounds
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    slideIn()
  }

  /// Clicks only on a button; beside them, and in the gaps between them, they go to the Peek's backdrop.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, let superview else { return nil }
    let local = convert(point, from: superview)
    let size = ShellGeometry.peekButtonSize
    for index in 0..<count {
      let y = Self.overflow + CGFloat(index) * (size.height + ShellGeometry.peekButtonSpacing)
      if CGRect(x: Self.overflow, y: y, width: size.width, height: size.height).contains(local) { return super.hitTest(point) }
    }
    return nil
  }

  /// Once per Peek, once it's in a window: the model at the end (in place, opaque), the animations from the start.
  private func slideIn() {
    guard window != nil, let entrance, entrance != shownEntrance, let layer else { return }
    shownEntrance = entrance
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = 1
    CATransaction.commit()
    guard AnimationPolicy.app.enabled else { return }
    let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + Motion.duration(Self.delay)
    let response = Motion.response(Self.response)
    for (keyPath, from, to) in [("opacity", 0.0, 1.0), ("transform.translation.x", Double(Self.slide), 0)] {
      let spring = CASpringAnimation(keyPath: keyPath)
      spring.mass = 1
      spring.stiffness = pow(2 * .pi / response, 2)
      spring.damping = 4 * .pi * Self.damping / response
      spring.fromValue = from
      spring.toValue = to
      spring.duration = spring.settlingDuration  // motion: the spring is built at the app's response
      spring.beginTime = begin  // motion: Motion.duration(Self.delay)
      spring.fillMode = .backwards
      layer.add(spring, forKey: "dew.peek.buttons.\(keyPath)")
    }
  }
}

/// Peek's page: a popup's browser view whose card opens like an eye the first time it shows (`PeekModalContainer`). A
/// mask on the card's layer grows from the slit to the full card with Core Animation (SwiftUI can't scale or clip a
/// native view), on the same spring as SwiftUI's shadow and outline; the page is laid out at its full size from the
/// start, so it's resized once.
struct PeekBrowserView: NSViewRepresentable {
  let handle: any BrowserHandle
  let presenter: ModalPresenter
  let size: CGSize
  let cornerRadius: CGFloat
  /// Animations are on: open like an eye (else it just shows).
  let opens: Bool

  func makeNSView(context: Context) -> BrowserContainerView { BrowserContainerView() }

  func updateNSView(_ view: BrowserContainerView, context: Context) {
    view.layer?.cornerRadius = cornerRadius
    guard presenter.holds(handle) else { return }
    handle.setVisible(true)
    view.show(handle.view, frame: CGRect(origin: .zero, size: size))
    if opens, !context.coordinator.opened, let layer = view.layer, size.width > 0, size.height > 0 {
      context.coordinator.opened = true
      Self.openLikeAnEye(layer, size: size, cornerRadius: cornerRadius)
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator {
    var opened = false
  }

  private static func openLikeAnEye(_ layer: CALayer, size: CGSize, cornerRadius: CGFloat) {
    let full = CGRect(origin: .zero, size: size)
    let slit = CGRect(x: 0, y: 0, width: size.width * PeekModalContainer.slitWidthShare, height: PeekModalContainer.slitHeight)
    let mask = CALayer()
    mask.backgroundColor = NSColor.black.cgColor
    mask.cornerRadius = cornerRadius
    mask.cornerCurve = .continuous
    mask.bounds = full
    mask.position = CGPoint(x: full.midX, y: full.midY)
    layer.mask = mask
    let open = PeekSpring.animation("bounds", from: NSValue(rect: slit), to: NSValue(rect: full))
    mask.add(open, forKey: "dew.peek.open")
    // Open: the card's own corners clip it again, and a later resize isn't held to the mask.
    Task { @MainActor [weak layer, weak mask] in
      try? await Task.sleep(for: .seconds(open.duration))
      if let layer, layer.mask === mask { layer.mask = nil }
    }
  }
}

/// The blur and dim over a page card behind a Peek, laid out on the shrunk card (`ShellGeometry.peekShrunk`: the modal
/// layer's for the main card, `ShellGeometry.peekBlurred`; the side card's host's for the side card, so it slides with
/// it, `SideCardHost`) and shrinking onto it from the full card as the Peek opens: only its look is animated (from a
/// gutter bigger), so it stays on the shrunk card whatever AppKit does to its layer. A light blur, the page still
/// showing through: the material at `blurStrength` over the page.
struct PeekBlurView: NSViewRepresentable {
  let cornerRadius: CGFloat
  let size: CGSize
  static let blurStrength: CGFloat = 0.45
  static let dim: CGFloat = 0.1

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.wantsLayer = true
    // Our material (MaxGlass.swift), rounded by its layer; the lab's Apple's arm keeps the system's.
    let blur: NSView
    #if DEW_MAX_GLASS_LAB   // APPLE-ARM
    if MaxGlass.drawsOwnMaterials {
      let own = MaxGlassMaterialView(material: .fullScreenUI)
      own.outline = .rect(radius: cornerRadius, continuous: false)
      blur = own
    } else {
      let system = NSVisualEffectView()
      system.material = .fullScreenUI
      system.blendingMode = .withinWindow
      system.state = .followsWindowActiveState
      system.maskImage = VisualEffectBackground.roundedMask(cornerRadius)
      blur = system
    }
    #else
    let own = MaxGlassMaterialView(material: .fullScreenUI)
    own.outline = .rect(radius: cornerRadius, continuous: false)
    blur = own
    #endif
    blur.alphaValue = Self.blurStrength(flat: MaxGlass.drawsFlat)
    blur.autoresizingMask = [.width, .height]
    let dim = NSView()
    dim.wantsLayer = true
    dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(Self.dim).cgColor
    dim.layer?.cornerRadius = cornerRadius   // the mask image rounds the blur only
    dim.layer?.cornerCurve = .continuous
    dim.autoresizingMask = [.width, .height]
    view.addSubview(blur)
    view.addSubview(dim)
    return view
  }

  /// The blur's strength: light, so the page still shows (`blurStrength`), but full over our flat colour (Reduce
  /// Transparency, unsupported glass), where a 45 % blur would leave the page sharp and legible under it.
  static func blurStrength(flat: Bool) -> CGFloat { flat ? 1 : blurStrength }

  func updateNSView(_ view: NSView, context: Context) {
    for sub in view.subviews { sub.frame = view.bounds }
    // Again on each update: a Reduce Transparency change made while a Peek is open takes at its next one (a Peek is
    // made anew each time it opens).
    if let blur = view.subviews.first { blur.alphaValue = Self.blurStrength(flat: MaxGlass.drawsFlat) }
    guard !context.coordinator.shrunk, AnimationPolicy.app.enabled, let layer = view.layer, size.width > 0 else { return }
    context.coordinator.shrunk = true
    // From the full card: a gutter more on every side.
    let gutter = 2 * ShellGeometry.margin
    let from = PeekSpring.transform(scale: CGSize(width: (size.width + gutter) / size.width, height: (size.height + gutter) / size.height),
                                    of: layer, size: size)
    layer.add(PeekSpring.animation("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: CATransform3DIdentity)),
              forKey: "dew.peek.scale")
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator {
    var shrunk = false
  }
}

/// A Peek button: the selected page row's pill (2026-10-29), its tint (`TabRowView.tabColor`) on the frame's
/// colour, embossed; lighter under the pointer; pressed, it sinks in like the pressed-in glass of a workspace tile.
private struct PeekButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(.primary)
      .modifier(Face(pressed: configuration.isPressed))
      .scaleEffect(configuration.isPressed ? 0.95 : 1)
      .animationWrapper(.interactiveSpring(), value: configuration.isPressed)
      .dewButtonPointer()
  }

  private struct Face: ViewModifier {
    let pressed: Bool
    @Environment(Palette.self) private var palette
    @State private var hovering = false

    func body(content: Content) -> some View {
      let radius = Metrics.tabRowCornerRadius
      let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
      let tint = palette.neutralSelection?.page ?? palette.accent.opacity(0.25)
      content
        .background {
          shape.fill(palette.background)
            .overlay(shape.fill(tint))
            .embossed(!pressed, cornerRadius: radius)
        }
        .overlay {
          if pressed { PressedInGlass(cornerRadius: radius).allowsHitTesting(false) }
          else if hovering { shape.fill(Color.primary.opacity(0.06)).allowsHitTesting(false) }
        }
        .contentShape(shape)
        // Pointer action: none — the hover look
        .onHover { hovering = $0 }
    }
  }
}

/// Hosts a popup's browser view (not a model tab).
struct PopupBrowserView: NSViewRepresentable {
  let handle: any BrowserHandle
  /// The window's questions holding the popup (the main window's or a mini-window's).
  let presenter: ModalPresenter
  let size: CGSize
  let cornerRadius: CGFloat
  func makeNSView(context: Context) -> BrowserContainerView { BrowserContainerView() }
  func updateNSView(_ view: BrowserContainerView, context: Context) {
    view.layer?.cornerRadius = cornerRadius
    // A window that just handed the popup to the other (its card still fading out) must not take the page back.
    guard presenter.holds(handle) else { return }
    handle.setVisible(true)
    view.show(handle.view, frame: CGRect(origin: .zero, size: size))
  }
}
