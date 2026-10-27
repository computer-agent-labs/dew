import AppKit
import DewCore
import SwiftUI

/// Invisible 0-width divider at the sidebar's trailing edge with an 8 pt hit area:
/// hover (50 ms) shows a 3 pt `secondary@0.5` bar at 70 % + resize cursor; drag resizes live (rubber band past
/// 350); release below 210 collapses to floating; double-click toggles the sidebar.
struct SidebarResizeDivider: View {
  let x: CGFloat
  let top: CGFloat
  let height: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovering = false
  @State private var showBar = false
  @State private var dragStartWidth: CGFloat?
  @State private var hoverTask: Task<Void, Never>?

  var body: some View {
    ZStack {
      Capsule()
        .fill(dragStartWidth != nil ? palette.accent : Color.secondary.opacity(0.5))
        .frame(width: 3)
        .opacity(showBar || dragStartWidth != nil ? 0.7 : 0)
    }
    .frame(width: 8, height: height)
    .contentShape(Rectangle())
    .dewPointerStyle(.frameResize(position: .trailing))
    .onHover { inside in
      hoverTask?.cancel()
      if inside {
        hoverTask = Task { @MainActor in
          do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
          withAppAnimation(.easeIn(duration: 0.2)) { showBar = true }
        }
      } else {
        withAppAnimation(.easeIn(duration: 0.1)) { showBar = false }
      }
    }
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .onChanged { value in
          let start = dragStartWidth ?? app.layout.savedLeftPanelWidth
          if dragStartWidth == nil { dragStartWidth = start }
          app.sidebar.liveResizeWidth = LayoutState.rubberBandedWidth(start + value.translation.width)
        }
        .onEnded { value in
          let start = dragStartWidth ?? app.layout.savedLeftPanelWidth
          dragStartWidth = nil
          app.sidebar.liveResizeWidth = nil
          withAppAnimation(.interactiveSpring(dampingFraction: 0.5)) {
            app.layout.leftPanelWidth = min(Metrics.sidebarMaxWidth, start + value.translation.width)
          }
        }
    )
    .simultaneousGesture(TapGesture(count: 2).onEnded {
      withAppAnimation(.fastSnap) { app.layout.showLeftPanel.toggle() }
    })
    .offset(x: x - 4, y: top)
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

  var body: some View {
    RoundedRectangle(cornerRadius: 5)
      .fill(hovering || dragStart != nil ? palette.accent : palette.background.highlighted(.medium))
      .frame(width: 4, height: 40)
      .scaleEffect(y: hovering || dragStart != nil ? 1.15 : 0.99)
      .opacity(dragStart != nil ? 0.7 : 1)
      .frame(width: gutterWidth, height: 80)
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
      .dewPointerStyle(.frameResize(position: .leading))
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
          .onChanged { value in
            let start = dragStart ?? (app.rightPanel.showing ? app.rightPanel.width : 0)
            if dragStart == nil { dragStart = start }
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
            withAppAnimation(.interactiveSpring(dampingFraction: 0.5)) {
              if app.rightPanel.width < Metrics.rightPanelMinWidth { app.rightPanel.showing = false }
            }
            app.refreshDisplayedTabs()
          }
      )
      .simultaneousGesture(TapGesture(count: 2).onEnded {
        withAppAnimation(.fastSnap) { app.rightPanel.toggleShowing() }
        app.refreshDisplayedTabs()
      })
      .animationWrapper(.interactiveSpring(), value: hovering)
      .offset(x: frame.minX - (gutterWidth - 4) / 2, y: frame.minY - 20)
  }
}

/// Drop targets over the side area while dragging a main tab ("hover mode"). Visual only: the drop
/// frame is registered by `SplitScreenDropTargetOverlay`.
struct SplitScreenDropTargets: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let hovered = app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true)
    ZStack {
      VisualEffectBackground()
      (hovered ? palette.accentAlt.opacity(0.3) : palette.accentAlt.opacity(0.1))
      Image(systemName: "rectangle.righthalf.inset.fill.arrow.right")
        .font(.system(size: 30, weight: .medium))
        .foregroundStyle(hovered ? Color.accentSide : Color.secondary.opacity(0.4))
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
    FadingDropTargetHost(content: AnyView(SplitScreenDropTargets().environment(app).environment(palette)), cornerRadius: cornerRadius)
      .background(GeometryReader { g in
        Color.clear.onAppear { app.sidebar.dropFrames.splitScreen = g.frame(in: .global) }
          .onChange(of: g.frame(in: .global)) { _, f in app.sidebar.dropFrames.splitScreen = f }
      })
      .onDisappear { app.sidebar.dropFrames.splitScreen = nil }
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
    lastFade = (from, to, duration)
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = from
    fade.toValue = to
    fade.duration = duration
    fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.opacity = to
    layer.add(fade, forKey: "dew.fade")
  }
}

struct VisualEffectBackground: NSViewRepresentable {
  var material: NSVisualEffectView.Material = .fullScreenUI
  var blending: NSVisualEffectView.BlendingMode = .withinWindow
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = material
    v.blendingMode = blending
    v.state = .followsWindowActiveState
    return v
  }
  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Modal layer: dim backdrop + the current UI-track modal; popups get the 548×548 container.
struct ModalLayer: View {
  let geometry: ShellGeometry
  @Environment(AppState.self) private var app

  var body: some View {
    if let modal = app.modals.current {
      ZStack {
        // A page's question leaves the shown sidebar usable: a site asking for a permission as its page showed took the
        // next click on a workspace tile or page row (it only answered the question). A hidden sidebar is still laid out
        // past the window's edge or over the page: no hole there.
        let size = geometry.input.windowSize
        let sidebar = geometry.sidebarPanelShown ? geometry.sidebarPanel ?? geometry.sidebar : geometry.sidebar
        let open = app.modals.isPageQuestion(modal) && geometry.input.sidebarVisible ? sidebar : .zero
        Color(white: 0.6).opacity(0.3).blendMode(.luminosity)
          .contentShape(Path { p in p.addRect(CGRect(origin: .zero, size: size)); p.addRect(open) }, eoFill: true)
          .onTapGesture { Self.backdropTapped(modal, in: app.modals, app: app) }
        // A popup's card is centred below the top bar.
        PresentedModalView(modal: modal, presenter: app.modals, popupSize: Metrics.popupModalSize)
          .offset(y: modal.isPopup ? Metrics.topBarHeight / 2 : 0)
      }
      .frame(width: geometry.input.windowSize.width, height: geometry.input.windowSize.height)
      .transition(.opacity)
    }
  }

  /// A click beside `presenter`'s modal (the main window's or a mini-window's): no to a prompt; a popup asks "Close
  /// pop-up?" first, Cancel re-shows the popup.
  static func backdropTapped(_ modal: ModalPresenter.Modal, in presenter: ModalPresenter, app: AppState) {
    if case .popup(let handle, _) = modal {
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
    } else {
      presenter.dismiss()
    }
  }
}

/// A UI-track modal's card: a prompt, or a popup (`popupSize`) under its action bar.
struct PresentedModalView: View {
  let modal: ModalPresenter.Modal
  let presenter: ModalPresenter
  let popupSize: CGSize

  var body: some View {
    if case .popup(let handle, let sourceID) = modal {
      PopupModalContainer(handle: handle, sourceTabID: sourceID, presenter: presenter, size: popupSize)
    } else {
      PromptModalView(modal: modal, presenter: presenter)
    }
  }
}

/// Popup modal: a 548×548 page card (smaller in a mini-window) with the floating action bar.
struct PopupModalContainer: View {
  let handle: any BrowserHandle
  let sourceTabID: UUID
  let presenter: ModalPresenter
  let size: CGSize
  @Environment(AppState.self) private var app

  var body: some View {
    VStack(alignment: .trailing, spacing: 8) {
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
      PopupBrowserView(handle: handle, presenter: presenter, size: size)
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
        .panelOverlay(showOverlay: true)
        .withElevation(.high)
    }
  }
}

/// Hosts a popup's browser view (not a model tab).
struct PopupBrowserView: NSViewRepresentable {
  let handle: any BrowserHandle
  /// The window's questions holding the popup (the main window's or a mini-window's).
  let presenter: ModalPresenter
  let size: CGSize
  func makeNSView(context: Context) -> BrowserContainerView { BrowserContainerView() }
  func updateNSView(_ view: BrowserContainerView, context: Context) {
    view.layer?.cornerRadius = 8
    // A window that just handed the popup to the other (its card still fading out) must not take the page back.
    guard presenter.holds(handle) else { return }
    handle.setVisible(true)
    view.show(handle.view, frame: CGRect(origin: .zero, size: size))
  }
}
