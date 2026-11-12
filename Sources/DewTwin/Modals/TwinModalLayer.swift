import AppKit
import DewCore

/// The command system's modal layer (Modals/CommandModalLayer.swift's `CommandModalLayer`, `CommandModalLayerHost` and
/// `ModalBackdropLayer`, in AppKit): the backdrop, fading in on slowSmooth and out on fastSnap, then the current modal
/// centred at its width (`ModalLayout`), its top `topOffset` plus the top bar below the window's top, with the floating
/// glass panel's shadow around it. Clicks and hover pass through while no command modal shows. Built afresh for each
/// presentation (`modalID`), as today's `.id(modalID)`.
///
/// Built so far: Lazy Search. Not built yet: every other command modal (a placeholder card says so), the blurred
/// backdrop and its peek, the shadow before macOS 26 (`TwinStub`).
@MainActor
final class TwinModalLayer: NSView {
  private let app: AppState
  private let system: CommandSystem
  private let backdrop = Backdrop()
  private let panelShadow = TwinCardShadow(style: .glassPanel)
  private var content: NSView?
  private var contentID: UUID?
  private var shown = false
  private var fade = 0
  private var topBarHeight: CGFloat = 0
  private var observation: TwinObservation?

  init(app: AppState, system: CommandSystem) {
    self.app = app
    self.system = system
    super.init(frame: .zero)
    wantsLayer = true
    backdrop.alphaValue = 0
    backdrop.isHidden = true
    backdrop.tap = { [weak system] in system?.env.modals.clickOut(keyboardShortcut: false) }
    addSubview(backdrop)
    addSubview(panelShadow)
    system.modalHostingView = self
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      let modals = self.system.env.modals
      _ = modals.modal
      _ = modals.modalID
      _ = modals.showingInMiniWindowTabID
      _ = modals.blurBackground
      _ = self.system.env.settings.settings.allowBlurBehindModals
    }, changed: { [weak self] _ in self?.sync() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `CommandModalHostingView.hitTest`: only while a command modal shows.
  override func hitTest(_ point: NSPoint) -> NSView? {
    CommandModalLayer.showsContent(system.env.modals) ? super.hitTest(point) : nil
  }

  /// The key that opened the command bar lays it out at once (`KeyboardMonitor.layOutCommandBar`), so its field takes the
  /// keys typed while it opens: the presentation is read now, not when the turn's updates run.
  override func layoutSubtreeIfNeeded() {
    sync()
    super.layoutSubtreeIfNeeded()
  }

  /// Where the layer is: the window's size, and the top bar's bottom (modals sit below it).
  func place(size: CGSize, topBarHeight: CGFloat) {
    self.topBarHeight = topBarHeight
    frame = CGRect(origin: .zero, size: size)
    needsLayout = true
  }

  private func sync() {
    let modals = system.env.modals
    let shows = modals.modal != nil && CommandModalLayer.showsContent(modals)
    // The backdrop, faded by the render server.
    if shows != shown {
      shown = shows
      fade += 1
      let generation = fade
      if shows {
        backdrop.restart(blur: system.env.settings.settings.allowBlurBehindModals && modals.blurBackground)
        backdrop.isHidden = false
      }
      let animation = AnimationPolicy.app(shows ? .slowSmooth : .fastSnap)
      TwinLayerMotion.set(backdrop.layer!, "opacity", to: shows ? 1 : 0, animation: animation)
      backdrop.alphaValue = shows ? 1 : 0
      DispatchQueue.main.asyncAfter(deadline: .now() + (animation?.duration ?? 0)) { [weak self] in
        guard let self, self.fade == generation, !self.shown else { return }
        self.backdrop.isHidden = true
      }
    }
    // The modal, made afresh for each presentation.
    let id = shows ? modals.modalID : nil
    if id != contentID {
      (content as? TwinLazySearch)?.dismantle()
      content?.removeFromSuperview()
      content = nil
      contentID = id
      if shows, let modal = modals.modal {
        let view: NSView
        if case .lazySearch(let request) = modal {
          view = TwinLazySearch(system: system, app: app, model: system.lazySearchModel(modalID: modals.modalID, request: request),
                                sessionID: modals.modalID)
        } else {
          view = TwinModalStub(app: app, title: modal.screenName) { [weak system] in system?.env.modals.dismiss() }
          TwinStub.notBuilt("command modal \(modal.screenName)")
        }
        addSubview(view)
        content = view
      }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    backdrop.frame = bounds
    let modals = system.env.modals
    guard let content, let modal = modals.modal else {
      panelShadow.isHidden = true
      return
    }
    let dimensions = ModalLayout.dimensions(for: modal)
    let width = dimensions.width.map { min($0, bounds.width) } ?? 480
    let height: CGFloat
    if let search = content as? TwinLazySearch {
      if search.frame.width != width { search.frame.size.width = width; search.layoutSubtreeIfNeeded() }
      height = dimensions.height ?? search.fittingHeight
    } else {
      height = dimensions.height ?? content.fittingSize.height
    }
    let top = ModalLayout.topOffset(for: modal, windowHeight: bounds.height) + (ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0)
    content.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: top, width: width, height: height)
    // `glassPanelShadow`: around the panel's glass, 1 pt in (its rim inset), outside it only.
    if LiquidGlass.isAvailable {
      panelShadow.isHidden = false
      panelShadow.frame = bounds
      panelShadow.show([TwinCardShadow.Card(rect: content.frame.insetBy(dx: 1, dy: 1), cornerRadius: 13, coverRadius: 13)], animation: nil)
    } else {
      panelShadow.isHidden = true
      TwinStub.notBuilt("modal elevation before macOS 26")
    }
  }

  /// The backdrop (`ModalBackdrop`): the luminosity tone and the darker surface; a click on it clicks out.
  final class Backdrop: NSView {
    var tap: (() -> Void)?
    private let surface = TwinSurfaceLayer()

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.addSublayer(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func restart(blur: Bool) {
      if blur { TwinStub.notBuilt("blurred backdrop behind Lazy Search and its peek") }
      surface.show(TwinCommandSurfaces.backdropTone(appearance: effectiveAppearance))
    }

    override func layout() {
      super.layout()
      surface.frame = bounds
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { tap?() }
  }
}

/// `ModalStubView`'s card, for the modals the twin doesn't have yet: the screen's name, "This screen isn't in this build."
/// and Got it!, on the panel colour.
@MainActor
final class TwinModalStub: NSView {
  private let title = NSTextField(labelWithString: "")
  private let text = NSTextField(labelWithString: "This screen isn't in this build.")
  private let button: NSButton

  init(app: AppState, title: String, dismiss: @escaping () -> Void) {
    button = NSButton(title: "Got it!", target: nil, action: nil)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 14
    layer?.cornerCurve = .continuous
    layer?.backgroundColor = app.palette.background.cgColor(in: effectiveAppearance)
    self.title.stringValue = title
    self.title.font = .systemFont(ofSize: 17, weight: .semibold)
    text.textColor = .secondaryLabelColor
    let action = ActionTarget(dismiss)
    button.target = action
    button.action = #selector(ActionTarget.run)
    objc_setAssociatedObject(button, "twin.action", action, .OBJC_ASSOCIATION_RETAIN)
    for view in [self.title, text, button] as [NSView] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize { NSSize(width: 360, height: 150) }

  override func layout() {
    super.layout()
    title.frame = CGRect(x: 24, y: 24, width: bounds.width - 48, height: 24)
    text.frame = CGRect(x: 24, y: 56, width: bounds.width - 48, height: 20)
    button.frame = CGRect(x: 24, y: bounds.height - 24 - 28, width: bounds.width - 48, height: 28)
  }

  private final class ActionTarget: NSObject {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
    @objc func run() { body() }
  }
}
