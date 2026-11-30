import AppKit
import DewCore
import SwiftUI

/// Fixed native viewport. SwiftUI supplies artwork; AppKit owns the clipping, visibility and motion.
struct WorkspaceSwipeCarousel: NSViewRepresentable {
  let swipe: WorkspaceSwipeState
  let workspace: Workspace
  @Environment(AppState.self) private var app

  func makeNSView(context: Context) -> WorkspaceSwipeView {
    let view = WorkspaceSwipeView(swipe: swipe)
    updateNSView(view, context: context)
    return view
  }

  func updateNSView(_ view: WorkspaceSwipeView, context: Context) {
    let environment = context.environment
    // The column's own host takes this copy of the environment whole, SwiftUI's accessibility state with it: copied
    // while no assistive app had asked yet (VoiceOver, Accessibility Inspector, a runner reading ids), it keeps that
    // host's tree empty (no title, applets, folder or page rows) until something else updates the carousel. Reading
    // it here makes SwiftUI update the carousel when it turns on, at an assistive app's first request, so the copy is
    // taken again in time for that request.
    _ = environment.accessibilityEnabled
    view.canWarm = { !app.workspaceRow.pointerPressed && !app.sidebar.isDragging && !app.workspaceRow.swipe.isActive
      && (app.workspaceRow.state.phase == .hidden || app.workspaceRow.state.phase == .open) }
    view.neighbours = {
      guard app.workspaceRow.isOn, let current = app.currentWorkspace else { return [:] }
      let list = app.library.visibleWorkspacesInThisWindow
      guard let index = list.firstIndex(of: current) else { return [:] }
      var wanted: [Int: Workspace] = [:]
      // 0: the current workspace's own preview, parked out of sight behind the real column. After a switch it is the
      // one just left, so a switch builds one preview (the far one ahead), not two (traced: ~45 ms each).
      for k in [-2, -1, 0, 1, 2] where list.indices.contains(index + k) { wanted[k] = list[index + k] }
      return wanted
    }
    view.update(workspace: workspace, app: app, environment: environment)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: WorkspaceSwipeView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 292, height: proposal.height ?? 600)
  }

  static func dismantleNSView(_ view: WorkspaceSwipeView, coordinator: ()) {
    view.swipe?.end()
    view.swipe?.view = nil
  }
}

/// Concrete root view for `LiveColumnHost` (avoids `AnyView` boxing on every sidebar update).
struct LiveColumnRoot: View {
  let workspace: Workspace?
  let environment: EnvironmentValues?

  var body: some View {
    if let workspace, let environment {
      TabColumnView(workspace: workspace)
        .coordinateSpace(name: WorkspaceRowSpace.name)
        .environment(\.self, environment)
    }
  }
}

/// Concrete root view for `WorkspacePreviewHost` (avoids `AnyView` boxing per preview build/refresh).
struct WorkspacePreviewRoot: View {
  let workspace: Workspace
  let size: CGSize
  let environment: EnvironmentValues

  var body: some View {
    WorkspaceColumnPreview(workspace: workspace, size: size)
      .environment(\.self, environment)
      .transaction { $0.animation = nil; $0.disablesAnimations = true }
  }
}

/// The column between workspaces, as desktop Spaces: the current column is the real one (its table never laid out again
/// while it moves); the neighbours (two each way) are live, read-only previews built at idle and kept detached while at
/// rest so zero off-screen SwiftUI hosting views sit in the view/AX/layout tree during panel moves, resizes, or palette
/// updates. A swipe attaches the immediate neighbours (`±1`) and moves two layers (Core Animation transforms): nothing
/// is built, laid out or drawn per trackpad packet, and nothing is ever rendered into a bitmap on the main thread (the
/// old screenshots of the neighbours, 0.3-0.5 s each, froze the app for up to 2 s at a time). A missing preview is
/// built at idle, one per run-loop turn, never during a press, a drag, a swipe or the row's drip.
final class WorkspaceSwipeView: NSView {
  weak var swipe: WorkspaceSwipeState?
  private let live = FlippedView()
  private let host = LiveColumnHost(rootView: LiveColumnRoot(workspace: nil, environment: nil))
  /// Clips the waiting neighbours away (they sit at ± one column and more). Hidden while at rest with no cover.
  private let viewport = WorkspacePreviewViewport()
  /// Carries the neighbours across with the fingers.
  private let strip = FlippedView()
  /// The neighbours' previews, by workspace, at their offset from the current one (−2…2; 0 is the current workspace's,
  /// cached detached unless it stands in for the live column, `cover`).
  private var previews: [UUID: WorkspacePreviewHost] = [:]
  private var offsets: [UUID: Int] = [:]
  /// Keys from `EnvironmentValues` that `TabColumnView` descendants read. `shellMotion` is intentionally omitted
  /// because nothing in the sidebar column reads it, preventing live-column rewrites on sidebar/split motion ticks.
  private struct LiveColumnKey: Equatable {
    var workspaceID: ObjectIdentifier
    var appID: ObjectIdentifier
    var paletteID: ObjectIdentifier
    var libraryID: ObjectIdentifier
    var faviconLoaderID: ObjectIdentifier
    var colorScheme: ColorScheme
    var contrast: ColorSchemeContrast
    var displayScale: CGFloat
    var pixelLength: CGFloat
    var dynamicTypeSize: DynamicTypeSize
    var legibilityWeight: LegibilityWeight?
    var layoutDirection: LayoutDirection
    var locale: Locale
    var accessibilityEnabled: Bool
    var reduceMotion: Bool
    var reduceTransparency: Bool
    var differentiateWithoutColor: Bool
    var invertColors: Bool
    var controlActiveState: ControlActiveState
    var isEnabled: Bool
    var wallpaperWindow: Bool
    var parked: Bool
    var overDesktop: Bool
    var edgeInset: CGFloat
    var contrastEdgeOver: Bool
    var sidebarShown: Bool
    var toolTipsHidden: Bool
    var toolTipLayer: DewToolTipLayer
    var toolTipUnderPanel: Bool
    var e2eFramesHidden: Bool
    var animationPolicy: AnimationPolicy
  }

  private var lastLiveKey: LiveColumnKey?
  private var previewEnvironment: EnvironmentValues?
  private var previewKey: WorkspacePreviewHost.AppliedKey?
  private var previewSize: CGSize = .zero
  private var warmup: DispatchWorkItem?
  private var swipeActive = false
  private var handingOff = false
  private var lastFrame: CFTimeInterval = 0
  private(set) var maxFrameGap: CFTimeInterval = 0
  private var maxTrackingFrameGap: CFTimeInterval = 0
  private var samplingMotion = false
  private var motionSampleLastFrame: CFTimeInterval = 0
  private(set) var maxMovingFrameGap: CFTimeInterval = 0
  private(set) var motionUpdates = 0
  private(set) var tableLayoutsDuringMotion = 0
  private var initialLayouts = 0
  private var displayLink: CADisplayLink?
  /// Offsets from the current workspace to the ones that should be waiting (`WorkspaceSwipeCarousel`).
  var neighbours: (() -> [Int: Workspace])?
  var canWarm: (() -> Bool)?
  var isCompositing: Bool { layer?.masksToBounds == true }
  var liveIsHidden: Bool { live.isHidden }
  /// A landed workspace's preview standing in for the real column until its list shows that workspace (a quick next
  /// swipe, or a click, ended the hand-over before it had).
  private var cover: (id: UUID, host: WorkspacePreviewHost)?
  var isCovered: Bool { cover != nil }
  override var isFlipped: Bool { true }

  init(swipe: WorkspaceSwipeState) {
    self.swipe = swipe
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = false
    live.wantsLayer = true
    live.clipsToBounds = false
    host.sizingOptions = []
    live.addSubview(host)
    addSubview(live)
    viewport.wantsLayer = true
    viewport.clipsToBounds = true
    viewport.layer?.masksToBounds = true
    viewport.isHidden = true
    addSubview(viewport)
    strip.wantsLayer = true
    strip.clipsToBounds = false
    viewport.addSubview(strip)
    swipe.view = self
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func currentPreviewKey(size: CGSize? = nil) -> WorkspacePreviewHost.AppliedKey? {
    let targetSize = size ?? bounds.size
    guard targetSize.width > 0, targetSize.height > 0, let environment = previewEnvironment else { return nil }
    return WorkspacePreviewHost.AppliedKey(
      size: targetSize,
      colorScheme: environment.colorScheme,
      contrast: environment.colorSchemeContrast,
      displayScale: environment.displayScale,
      wallpaperWindow: environment.maxGlassWallpaperWindow,
      parked: environment.maxGlassParked)
  }

  private func refreshIfNeeded(_ previewHost: WorkspacePreviewHost) {
    guard let key = currentPreviewKey(),
          previewHost.appliedKey != key,
          let workspace = previewHost.workspace, let environment = previewEnvironment else { return }
    previewHost.rootView = WorkspacePreviewRoot(workspace: workspace, size: key.size, environment: environment)
    previewHost.appliedKey = key
  }

  func update(workspace: Workspace, app: AppState, environment: EnvironmentValues) {
    let liveKey = LiveColumnKey(
      workspaceID: ObjectIdentifier(workspace),
      appID: ObjectIdentifier(app),
      paletteID: ObjectIdentifier(app.palette),
      libraryID: ObjectIdentifier(app.library),
      faviconLoaderID: ObjectIdentifier(environment.faviconLoader),
      colorScheme: environment.colorScheme,
      contrast: environment.colorSchemeContrast,
      displayScale: environment.displayScale,
      pixelLength: environment.pixelLength,
      dynamicTypeSize: environment.dynamicTypeSize,
      legibilityWeight: environment.legibilityWeight,
      layoutDirection: environment.layoutDirection,
      locale: environment.locale,
      accessibilityEnabled: environment.accessibilityEnabled,
      reduceMotion: environment.accessibilityReduceMotion,
      reduceTransparency: environment.accessibilityReduceTransparency,
      differentiateWithoutColor: environment.accessibilityDifferentiateWithoutColor,
      invertColors: environment.accessibilityInvertColors,
      controlActiveState: environment.controlActiveState,
      isEnabled: environment.isEnabled,
      wallpaperWindow: environment.maxGlassWallpaperWindow,
      parked: environment.maxGlassParked,
      overDesktop: environment.maxGlassOverDesktop,
      edgeInset: environment.maxGlassEdgeInset,
      contrastEdgeOver: environment.maxGlassContrastEdgeOver,
      sidebarShown: environment.sidebarShown,
      toolTipsHidden: environment.dewToolTipsHidden,
      toolTipLayer: environment.dewToolTipLayer,
      toolTipUnderPanel: environment.dewToolTipUnderPanel,
      e2eFramesHidden: environment.e2eFramesHidden,
      animationPolicy: environment.animationPolicy)
    if lastLiveKey != liveKey {
      lastLiveKey = liveKey
      host.rootView = LiveColumnRoot(workspace: workspace, environment: environment)
    }
    previewEnvironment = environment
    let key = currentPreviewKey()
    // Attached previews take appearance / contrast / scale / glass updates at once; detached previews refresh on attach.
    if previewKey != key {
      previewKey = key
      for previewHost in previews.values where previewHost.superview != nil {
        refreshIfNeeded(previewHost)
      }
    }
    if !swipeActive { placePreviews(active: false) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil, !swipeActive { placePreviews(active: false) }
  }

  override func layout() {
    super.layout()
    if live.frame != bounds || host.frame != live.bounds || viewport.frame != bounds || strip.frame != viewport.bounds {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      if live.frame != bounds { live.frame = bounds }
      if host.frame != live.bounds { host.frame = live.bounds }
      if viewport.frame != bounds { viewport.frame = bounds }
      if strip.frame != viewport.bounds { strip.frame = viewport.bounds }
      CATransaction.commit()
    }
    if previewSize != bounds.size {
      previewSize = bounds.size
      previewKey = currentPreviewKey()
      // A new height shows a different number of pages; only attached previews update synchronously during resize,
      // while detached cached previews refresh lazily when next attached.
      for previewHost in previews.values where previewHost.superview != nil {
        refreshIfNeeded(previewHost)
      }
    }
    if !swipeActive { placePreviews(active: false) }
  }

  /// Keeps cached neighbour previews pruned and up to date. At rest (`!active`), every preview except an active `cover`
  /// stays detached from `strip` with `viewport` hidden so off-screen previews add zero layout/AX/observation cost.
  /// During an active swipe (`active`), the immediate neighbours (`±1`) and any `cover` attach into `strip`.
  private func placePreviews(active: Bool) {
    let wanted = neighbours?() ?? [:]
    // If a subsequent switch landed on a different workspace while a previous cover was still awaiting uncover, clear it.
    if !active, let existing = cover, let current = wanted[0], existing.id != current.id {
      existing.host.removeFromSuperview()
      existing.host.isHidden = true
      cover = nil
      live.isHidden = false
    }
    var next: [UUID: Int] = [:]
    next.reserveCapacity(wanted.count + (cover != nil ? 1 : 0))
    for (k, workspace) in wanted { next[workspace.id] = k }
    if let cover { next[cover.id] = 0 }
    for (id, previewHost) in previews where next[id] == nil {
      previewHost.removeFromSuperview()
      previews[id] = nil
    }
    offsets = next
    let showViewport = active || cover != nil
    let pitch = bounds.width + 8
    let targetKey = currentPreviewKey()
    var needsTransaction = viewport.isHidden == showViewport
    if !needsTransaction {
      for (id, previewHost) in previews {
        let k = offsets[id] ?? 0
        let shouldAttach = cover?.id == id || (active && abs(k) == 1)
        if shouldAttach {
          let targetFrame = bounds.offsetBy(dx: CGFloat(cover?.id == id ? 0 : k) * pitch, dy: 0)
          if previewHost.superview !== strip || previewHost.frame != targetFrame || previewHost.isHidden
              || (targetKey != nil && previewHost.appliedKey != targetKey) {
            needsTransaction = true
            break
          }
        } else if previewHost.superview != nil || !previewHost.isHidden {
          needsTransaction = true
          break
        }
      }
    }
    if needsTransaction {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for (id, previewHost) in previews {
        let k = offsets[id] ?? 0
        let shouldAttach = cover?.id == id || (active && abs(k) == 1)
        if shouldAttach {
          refreshIfNeeded(previewHost)
          if previewHost.superview !== strip { strip.addSubview(previewHost) }
          let targetFrame = bounds.offsetBy(dx: CGFloat(cover?.id == id ? 0 : k) * pitch, dy: 0)
          if previewHost.frame != targetFrame { previewHost.frame = targetFrame }
          if previewHost.isHidden { previewHost.isHidden = false }
        } else {
          if previewHost.superview != nil { previewHost.removeFromSuperview() }
          if !previewHost.isHidden { previewHost.isHidden = true }
        }
      }
      if viewport.isHidden == showViewport { viewport.isHidden = !showViewport }
      CATransaction.commit()
    }
    if !active, wanted.values.contains(where: { previews[$0.id] == nil }) { scheduleWarmup() }
  }

  private func scheduleWarmup(after delay: TimeInterval = 0.25) {
    warmup?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.warmOne() }
    warmup = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  /// One missing neighbour, nearest first; then the next on a later turn.
  private func warmOne() {
    guard !bounds.isEmpty, window != nil else { return }
    guard !swipeActive, swipe?.isActive != true, canWarm?() != false else { scheduleWarmup(); return }
    let wanted = neighbours?() ?? [:]
    // The next ones first, then the current one's (the next switch's "just left"), then the far ones.
    func rank(_ k: Int) -> Int { k == 0 ? 1 : abs(k) == 1 ? 0 : 2 }
    guard let pick = wanted.filter({ previews[$0.value.id] == nil }).min(by: { rank($0.key) < rank($1.key) }) else { return }
    build(pick.value, at: pick.key)
    if wanted.contains(where: { previews[$0.value.id] == nil }) { scheduleWarmup(after: 0.05) }
  }

  @discardableResult
  private func build(_ workspace: Workspace, at k: Int) -> WorkspacePreviewHost? {
    guard let environment = previewEnvironment else { return nil }
    let started = CACurrentMediaTime()
    SwitchCost.count("preview.build")
    let previewHost = WorkspacePreviewHost(rootView: WorkspacePreviewRoot(workspace: workspace, size: bounds.size, environment: environment))
    previewHost.workspace = workspace
    previewHost.appliedKey = currentPreviewKey()
    previewHost.sizingOptions = []
    let shouldAttach = cover?.id == workspace.id || (swipeActive && abs(k) == 1)
    let pitch = bounds.width + 8
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if shouldAttach {
      previewHost.frame = bounds.offsetBy(dx: CGFloat(cover?.id == workspace.id ? 0 : k) * pitch, dy: 0)
      previewHost.isHidden = false
      viewport.isHidden = false
      strip.addSubview(previewHost)
      previewHost.layoutSubtreeIfNeeded()
    } else {
      // Materialize SwiftUI's view graph off-screen (clipped by `viewport`) during idle warmup, then detach immediately
      // so zero off-screen preview hosting views remain in the view/AX/layout hierarchy while at rest.
      if !bounds.isEmpty, window != nil {
        let wasViewportHidden = viewport.isHidden
        previewHost.frame = bounds.offsetBy(dx: CGFloat(k == 0 ? 1 : k) * pitch, dy: 0)
        previewHost.isHidden = false
        viewport.isHidden = false
        strip.addSubview(previewHost)
        previewHost.layoutSubtreeIfNeeded()
        previewHost.removeFromSuperview()
        viewport.isHidden = wasViewportHidden
      }
      previewHost.frame = bounds.offsetBy(dx: CGFloat(k) * pitch, dy: 0)
      previewHost.isHidden = true
    }
    CATransaction.commit()
    previews[workspace.id] = previewHost
    offsets[workspace.id] = k
    workspaceRowLog.debug("swipe preview built k=\(k) ms=\((CACurrentMediaTime() - started) * 1000, privacy: .public)")
    return previewHost
  }

  /// Temporarily attaches and refreshes a cached preview for test rendering (`debugPreviewMismatch`, `nextPreviewHasInk`),
  /// restoring its exact detached/hidden/viewport state afterwards.
  private func withRenderedPreview<T>(_ previewHost: WorkspacePreviewHost, at frame: CGRect, _ body: @MainActor () -> T) -> T {
    let wasViewportHidden = viewport.isHidden
    let wasHidden = previewHost.isHidden
    let wasDetached = previewHost.superview == nil
    let oldFrame = previewHost.frame
    refreshIfNeeded(previewHost)
    if wasDetached {
      previewHost.frame = frame
      strip.addSubview(previewHost)
    }
    viewport.isHidden = false
    previewHost.isHidden = false
    previewHost.layoutSubtreeIfNeeded()
    defer {
      previewHost.isHidden = wasHidden
      if wasDetached {
        previewHost.removeFromSuperview()
        previewHost.frame = oldFrame
      }
      viewport.isHidden = wasViewportHidden
    }
    return body()
  }

  /// Test only (renders both): how far the current workspace's parked preview differs from the real column, as the
  /// share of compared pixels that differ visibly (any channel off by more than 40 of 255), over the column's top
  /// `height` points; nil without a parked preview. Both images are written next to the E2E's temp files for a look.
  func debugPreviewMismatch(height: CGFloat) -> Double? {
    guard let id = offsets.first(where: { $0.value == 0 })?.key, let parked = previews[id] else { return nil }
    return withRenderedPreview(parked, at: bounds) {
      let rect = CGRect(x: 0, y: 0, width: bounds.width, height: min(height, bounds.height))
      @MainActor func render(_ view: NSView) -> CGImage? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: rep)
        return rep.cgImage
      }
      guard let a = render(host), let b = render(parked) else { return nil }
      for (name, image) in [("live", a), ("preview", b)] {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wsrow-preview-check-\(name).png")
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
      }
      let w = Int(rect.width), h = Int(rect.height)
      guard w > 0, h > 0 else { return nil }
      func pixels(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { bytes in
          let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
          context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return data
      }
      let pa = pixels(a), pb = pixels(b)
      var differing = 0
      for i in stride(from: 0, to: pa.count, by: 4) {
        if (0..<4).contains(where: { abs(Int(pa[i + $0]) - Int(pb[i + $0])) > 40 }) { differing += 1 }
      }
      return Double(differing) / Double(w * h)
    }
  }

  /// The current workspace's own preview is built, parked behind the real column (tests).
  var currentPreviewBuilt: Bool { offsets.contains { $0.value == 0 && previews[$0.key] != nil } }
  /// The workspace whose preview waits `k` columns from the current one (tests).
  func debugPreviewID(at k: Int) -> UUID? { offsets.first { $0.value == k }?.key }

  /// The UI regression rejects a blank neighbour: the next one's preview has drawn something (test only: it renders it).
  var nextPreviewHasInk: Bool {
    guard let id = offsets.first(where: { $0.value == 1 })?.key, let previewHost = previews[id] else { return false }
    let targetFrame = bounds.offsetBy(dx: bounds.width + 8, dy: 0)
    return withRenderedPreview(previewHost, at: targetFrame) {
      guard let rep = previewHost.bitmapImageRepForCachingDisplay(in: previewHost.bounds) else { return false }
      previewHost.cacheDisplay(in: previewHost.bounds, to: rep)
      guard let image = rep.cgImage else { return false }
      var pixels = [UInt8](repeating: 0, count: 32 * 32 * 4)
      return pixels.withUnsafeMutableBytes { bytes in
        guard let context = CGContext(data: bytes.baseAddress, width: 32, height: 32, bitsPerComponent: 8,
          bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        let values = bytes.bindMemory(to: UInt8.self)
        return stride(from: 3, to: values.count, by: 4).filter { values[$0] > 16 }.count > 5
      }
    }
  }

  func begin(previous: Workspace?, next: Workspace?) {
    swipeActive = true
    warmup?.cancel()
    layoutSubtreeIfNeeded()
    placePreviews(active: true)
    for subview in strip.subviews { subview.layoutSubtreeIfNeeded() }
    // A neighbour not built yet (a swipe right after a switch) is built once the fingers head its way, once (never
    // per packet), so a swipe the other way never pays for it.
    pending = [-1: previous, 1: next].compactMapValues { workspace in
      workspace.flatMap { previews[$0.id] == nil ? $0 : nil }
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // The moving column stays inside the sidebar's column.
    layer?.masksToBounds = true
    CATransaction.commit()
    initialLayouts = SidebarCellCounters.layouts
    motionUpdates = 0
    maxFrameGap = 0
    maxTrackingFrameGap = 0
    handingOff = false
    lastFrame = 0
    displayLink?.invalidate()
    displayLink = nil
    let link = displayLink(target: SwipeDisplayLink(self), selector: #selector(SwipeDisplayLink.tick(_:)))
    link.add(to: .main, forMode: .common)
    displayLink = link
    workspaceRowLog.debug("swipe began previews=\(self.previews.count)")
  }

  /// Neighbours this swipe still lacks, by side.
  private var pending: [Int: Workspace] = [:]

  func move(to x: CGFloat) {
    if x != 0, let workspace = pending.removeValue(forKey: x > 0 ? -1 : 1) { build(workspace, at: x > 0 ? -1 : 1) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let t = CATransform3DMakeTranslation(x, 0, 0)
    strip.layer?.transform = t
    live.layer?.transform = t
    CATransaction.commit()
    motionUpdates += 1
  }

  /// The synthetic progress test samples continuous movement separately from its deliberate stationary hold.
  func beginMotionSample() {
    maxMovingFrameGap = 0
    motionSampleLastFrame = 0
    samplingMotion = true
  }

  func endMotionSample() { samplingMotion = false }

  fileprivate func frameTick(_ link: CADisplayLink) {
    if samplingMotion {
      if motionSampleLastFrame > 0 { maxMovingFrameGap = max(maxMovingFrameGap, link.timestamp - motionSampleLastFrame) }
      motionSampleLastFrame = link.timestamp
    }
    if lastFrame > 0 {
      let gap = link.timestamp - lastFrame
      maxFrameGap = max(maxFrameGap, gap)
      if !handingOff { maxTrackingFrameGap = max(maxTrackingFrameGap, gap) }
    }
    lastFrame = link.timestamp
  }

  /// Landed: the neighbour's preview stays where the fingers left it, filling the column, while the real column (now
  /// one column off to the side, clipped away, still drawing) switches to that workspace out of sight.
  func land(previous: Bool) {
    handingOff = true
    move(to: (previous ? 1 : -1) * (bounds.width + 8))
  }

  /// The landed workspace's preview (in the column now, as the swipe left it) stays over the real column, in place.
  func coverLive(with workspace: Workspace) {
    guard let previewHost = previews[workspace.id] ?? build(workspace, at: 0) else { return }
    refreshIfNeeded(previewHost)
    let previousCover = cover
    cover = (workspace.id, previewHost)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let old = previousCover, old.id != workspace.id {
      old.host.removeFromSuperview()
      old.host.isHidden = true
    }
    viewport.isHidden = false
    if previewHost.superview !== strip { strip.addSubview(previewHost) }
    previewHost.frame = bounds
    previewHost.isHidden = false
    previewHost.layoutSubtreeIfNeeded()
    live.isHidden = true
    CATransaction.commit()
  }

  /// The real column shows again (one transaction); the stand-in stays cached detached at rest, or attached if an active
  /// swipe needs it at `±1`, or goes.
  func uncover(_ id: UUID) {
    guard let cover, cover.id == id else { return }
    self.cover = nil
    let k = (neighbours?() ?? [:]).first(where: { $0.value.id == id })?.key
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    live.isHidden = false
    if let k {
      offsets[id] = k
      if swipeActive && abs(k) == 1 {
        refreshIfNeeded(cover.host)
        if cover.host.superview !== strip { strip.addSubview(cover.host) }
        cover.host.frame = bounds.offsetBy(dx: CGFloat(k) * (bounds.width + 8), dy: 0)
        cover.host.isHidden = false
      } else {
        cover.host.removeFromSuperview()
        cover.host.isHidden = true
      }
    } else {
      cover.host.removeFromSuperview()
      previews[id] = nil
      offsets[id] = nil
    }
    if !swipeActive { viewport.isHidden = true }
    CATransaction.commit()
  }

  func prepareLive() {
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
  }

  func end() {
    swipeActive = false
    displayLink?.invalidate()
    displayLink = nil
    tableLayoutsDuringMotion = SidebarCellCounters.layouts - initialLayouts
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // One transaction: the real column back in place as the preview leaves.
    live.layer?.transform = CATransform3DIdentity
    strip.layer?.transform = CATransform3DIdentity
    layer?.masksToBounds = false
    live.isHidden = cover != nil
    CATransaction.commit()
    handingOff = false
    pending = [:]
    placePreviews(active: false)
    // Nothing moves now: the neighbour a quick next swipe needs (the workspace just left) is built at once.
    // The missing one (the far one ahead) is built once things are quiet: not during the hand-over, and a quick next
    // swipe finds its neighbours already waiting (the one ahead, and the one just left, parked).
    if offsets.contains(where: { previews[$0.key] == nil }) { scheduleWarmup(after: 0.25) }
    workspaceRowLog.debug("swipe ended updates=\(self.motionUpdates) maxFrameGapMs=\(self.maxFrameGap * 1000, privacy: .public) trackingFrameGapMs=\(self.maxTrackingFrameGap * 1000, privacy: .public) tableLayouts=\(self.tableLayoutsDuringMotion)")
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    if swipeActive || swipe?.isActive == true { return self }
    let hit = super.hitTest(point)
    // The waiting neighbours never take the pointer.
    if let hit, hit === viewport || hit.isDescendant(of: viewport) { return nil }
    return hit
  }
}

/// Clips the neighbours away and never takes the pointer.
final class WorkspacePreviewViewport: NSView {
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A neighbour's preview: drawn, never interactive (no clicks, hovers, cursors or tooltips; it waits beside the
/// column, over the page, where its hover areas would otherwise answer the pointer).
/// The real column's host; its layout passes are timed (`SwitchCost`).
final class LiveColumnHost: NSHostingView<LiveColumnRoot> {
  private var hoverCovered = false

  override func layout() {
    let t0 = CACurrentMediaTime()
    super.layout()
    SwitchCost.add("layout.column", ms: (CACurrentMediaTime() - t0) * 1000)
  }

  private func isHoverSuppressed(at windowPoint: NSPoint) -> Bool {
    if isUnderDewModal(at: windowPoint) { return true }
    guard RootHoverBypass.enabled, let window, window.attachedSheet == nil,
          let controller = window.windowController as? MainWindowController else { return false }
    let app = controller.app
    guard !app.showsWelcomeCard, !app.showsThemePicker, !app.buttonEditing.isEditing, !app.isAnyModalShowing,
          !app.missionControlBlur, app.signInIntro == nil,
          !app.sidebar.isDragging, !app.workspaceRow.isVisible, !app.workspaceRow.swipe.isActive,
          app.workspaceRow.swipe.view?.isCovered != true,
          !app.layout.showingLeftPanelPopover, !app.layout.showingExtensionPopover,
          app.extensions?.popup?.placement != .anchored,
          app.layout.sidebarVisible,
          let list = app.tabListContainer, list.window === window, !list.isHiddenOrHasHiddenAncestor else { return false }
    let insetX = TabListContainerView.bleed + 4
    let rect = list.bounds.insetBy(dx: insetX, dy: 4)
    return rect.width > 0 && rect.height > 0 && rect.contains(list.convert(windowPoint, from: nil))
  }

  private var hoverTrackingArea: NSTrackingArea? {
    trackingAreas.first(where: { $0.owner === self && $0.options.contains(.mouseMoved) })
      ?? trackingAreas.first(where: { $0.owner === self && $0.options.contains(.mouseEnteredAndExited) })
  }

  // Pointer action: none — plumbing: skip column SwiftUI hover walks while pointer is inside the self-tracked tab list
  override func mouseEntered(with event: NSEvent) {
    guard event.trackingArea === hoverTrackingArea else { return super.mouseEntered(with: event) }
    hoverCovered = isHoverSuppressed(at: event.locationInWindow)
    if !hoverCovered { super.mouseEntered(with: event) }
  }

  // Pointer action: none — plumbing: skip column SwiftUI hover walks while pointer is inside the self-tracked tab list
  override func mouseMoved(with event: NSEvent) {
    if isHoverSuppressed(at: event.locationInWindow) {
      if !hoverCovered, let exit = ownAreaEvent(.mouseExited, like: event) { super.mouseExited(with: exit) }
      hoverCovered = true
      return
    }
    if hoverCovered {
      hoverCovered = false
      if let entry = ownAreaEvent(.mouseEntered, like: event) { super.mouseEntered(with: entry) }
    }
    super.mouseMoved(with: event)
  }

  // Pointer action: none — plumbing: skip column SwiftUI hover walks while pointer is inside the self-tracked tab list
  override func mouseExited(with event: NSEvent) {
    guard event.trackingArea === hoverTrackingArea else { return super.mouseExited(with: event) }
    let told = hoverCovered
    hoverCovered = false
    if !told { super.mouseExited(with: event) }
  }

  private func ownAreaEvent(_ type: NSEvent.EventType, like event: NSEvent) -> NSEvent? {
    guard let area = hoverTrackingArea, let window else { return nil }
    return NSEvent.enterExitEvent(with: type, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                                  timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                  trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)
  }

  /// After a run of panel presses, workspace switches and page changes, SwiftUI can come to answer a point over the
  /// page list itself, with the list laid out and drawn under it and AppKit's frames holding the point: neither hover
  /// nor a click then reaches the rows, and it lasts (`sidebar-abuse`, about one run in three on a busy Mac). Nothing
  /// of SwiftUI's own sits over the list, so such a point goes to the list's view.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    guard hit === self, let list = Self.list(in: self), !list.isHiddenOrHasHiddenAncestor,
          let listSuperview = list.superview else { return hit }
    return list.hitTest(listSuperview.convert(point, from: superview)) ?? hit
  }

  /// The column's page list (`TabListTable`'s view), under SwiftUI's platform view host.
  private static func list(in view: NSView) -> TabListContainerView? {
    for sub in view.subviews {
      if let list = sub as? TabListContainerView { return list }
      if let found = list(in: sub) { return found }
    }
    return nil
  }
}

final class WorkspacePreviewHost: NSHostingView<WorkspacePreviewRoot> {
  struct AppliedKey: Equatable {
    var size: CGSize
    var colorScheme: ColorScheme
    var contrast: ColorSchemeContrast
    var displayScale: CGFloat
    var wallpaperWindow: Bool
    var parked: Bool
  }

  weak var workspace: Workspace?
  var appliedKey: AppliedKey?

  required init(rootView: WorkspacePreviewRoot) {
    super.init(rootView: rootView)
    identifier = NSUserInterfaceItemIdentifier(E2EViewFrames.previewIdentifier)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func layout() {
    let t0 = CACurrentMediaTime()
    super.layout()
    SwitchCost.add("layout.preview", ms: (CACurrentMediaTime() - t0) * 1000)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
  }
  override func resetCursorRects() {}
  override var acceptsFirstResponder: Bool { false }
}

@MainActor
private final class SwipeDisplayLink: NSObject {
  weak var view: WorkspaceSwipeView?
  init(_ view: WorkspaceSwipeView) { self.view = view }
  @objc func tick(_ link: CADisplayLink) { view?.frameTick(link) }
}

private struct SidebarPreviewKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
  /// Drawn as a preview (a swipe's neighbour column): no drop frames, hovers, menus or reports to the app.
  var sidebarPreview: Bool {
    get { self[SidebarPreviewKey.self] }
    set { self[SidebarPreviewKey.self] = newValue }
  }
}

/// The workspace's actions row at rest (`WorkspaceActionsRow`: the hairline, Tidy's broom, Clear), drawn only: no
/// buttons, hovers or test frames in a preview.
private struct WorkspaceActionsPreview: View {
  let workspace: Workspace
  /// The list's first row (no Locked section above it).
  let atTop: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    // Tidy is private: the row shows no broom.
    let showsTidy = false
    let canTidy = false
    let canClear = workspace.tabs.contains(where: LockedSection.isClearTarget)
    HStack(spacing: 0) {
      // `TidyWaveLine`'s resting hairline.
      Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 0.5).frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.leading, 7)
        .padding(.trailing, 8)
      HStack(spacing: 4) {
        if showsTidy {
          DewImage.symbol(.tidyBroom)
            .resizable()
            .renderingMode(.template)
            .foregroundStyle(Color.primary.opacity(0.65))
            .frame(width: 15, height: 15)
            .frame(width: 26, height: WorkspaceActionsRow.height)
            .opacity(canTidy ? 1 : 0.45)
        }
        Text("Clear")
          .font(.system(size: 12, weight: .medium))
          .foregroundColor(Color.primary.opacity(0.65))
          .padding(.horizontal, 7)
          .frame(height: WorkspaceActionsRow.height)
          .opacity(canClear ? 1 : 0.45)
      }
      .fixedSize()
      .layoutPriority(1)
    }
    .padding(.leading, Metrics.tabContentInset - 7)
    .padding(.trailing, Metrics.tabContentInset - 10)
    .frame(height: WorkspaceActionsRow.height)
    // As the list's row (`WorkspaceActionsRow.rowHeight`).
    .padding(.top, atTop ? 0 : WorkspaceActionsRow.roomBelow)
    .padding(.bottom, WorkspaceActionsRow.roomBelow)
  }
}

/// A workspace's column as the sidebar would show it, read-only: its applets, its title, and the page rows that fit,
/// drawn with the list's own row views (`TabRowCell`, folders, dividers, section labels) in the list's row heights.
struct WorkspaceColumnPreview: View {
  let workspace: Workspace
  /// The column's size: only the pages that fit are built, and the preview never grows past it (a taller one was
  /// centred by its hosting view, its applets and title cut off above: 2026-11-08).
  let size: CGSize
  @Environment(AppState.self) private var app

  var body: some View {
    let showsApplets = app.actions.showsApplets(in: workspace)
    VStack(alignment: .leading, spacing: 0) {
      if showsApplets {
        AppletsSectionView(workspace: workspace)
          .padding(.bottom, TabColumnView.appletsToTitle)
      }
      let classicSidebar = !app.preferences.lockedSectionEnabled && !workspace.isAgents
      WorkspaceTitlePreview(workspace: workspace)
        .padding(.bottom, classicSidebar ? TabColumnView.titleToActions : TabColumnView.titleToList(of: workspace))
      if classicSidebar {
        // With Classic sidebar on, as the column has it: the line above the list.
        WorkspaceActionsPreview(workspace: workspace, atTop: true).frame(height: WorkspaceActionsRow.rowHeight(atTop: true))
      }
      // The list's rows as it shows them: the Locked section, the hairline, the New Page button, the pages.
      let rows = Array(SidebarRowsBuilder.rows(for: workspace, drag: nil)
        .prefix(max(1, Int(size.height / Metrics.tabRowPitch) + 1)))
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          PreviewRow(row: row, workspace: workspace, atTop: index == 0)
        }
      }
      Spacer(minLength: 0)
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .clipped()
    .environment(\.sidebarPreview, true)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// One list row of a preview, at the list's height for it.
private struct PreviewRow: View {
  let row: SidebarRow
  let workspace: Workspace
  let atTop: Bool

  var body: some View {
    let card = (row.card?.paddingTop ?? 0) + (row.card?.paddingBottom ?? 0)
    Group {
      switch row.kind {
      case .header(let section):
        TabListDividerView(section: section, atTop: atTop).frame(height: TabListDividerView.height(atTop: atTop))
      case .actions:
        WorkspaceActionsPreview(workspace: workspace, atTop: atTop).frame(height: WorkspaceActionsRow.rowHeight(atTop: atTop))
      case .tab(let tab, let section):
        TabRowCell(tab: tab, section: section, rowID: row.id, card: row.card).frame(height: Metrics.tabRowPitch + card)
      case .createPage(let section):
        CreatePageButtonView(section: section, workspace: workspace).frame(height: Metrics.tabRowPitch)
      case .folder(let folder):
        FolderRowView(folder: folder, card: row.card).frame(height: Metrics.tabRowPitch + card)
      case .divider(let divider, let folder):
        DividerRowView(divider: divider, folder: folder, card: row.card).frame(height: FolderMetrics.dividerRowHeight + card)
      case .sideLockLine:
        SideLockLine().frame(height: SideLockLine.rowHeight)
      case .lockDropArea(taken: false):
        LockDropAreaView(isTargeted: false).frame(height: LockDropAreaView.height(width: 0))
      case .emptyDropArea, .folderDropArea, .lockDropArea:
        Color.clear.frame(height: Metrics.tabRowPitch)
      case .newChat:
        Color.clear.frame(height: Metrics.tabRowPitch)
      case .liveWall:
        Color.clear.frame(height: Metrics.tabRowPitch)
      case .hubHeader:
        Color.clear.frame(height: TabListRowMetrics.dividerHeight(atTop: false))
      }
    }
  }
}

/// The title as `WorkspaceRowTitleView` draws it at rest (the icon in the favicon column, then the name), without its
/// controls: a swipe slides in the title the commit lands on (it still drew the old name-then-icon).
private struct WorkspaceTitlePreview: View {
  let workspace: Workspace

  var body: some View {
    HStack(spacing: WorkspaceRowTitleView.nameGap) {
      WorkspaceIconOrGlyph(workspace: workspace, glyphSize: 14 * 4 / 3) {
        SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: 14), size: Metrics.workspaceTitleIconSize,
                        ignoreSizeForIcons: true, imageCornerRadius: 4, maxGlyphWidth: Metrics.workspaceTitleIconSize + 6)
      }
        .frame(height: Metrics.workspaceTitleIconSize)
        .frame(width: Metrics.leftIconWidth)
        .offset(y: -WorkspaceRowTitleView.iconLift)   // level with the name, as the title's
      if workspace.isPrivate && workspace.icon != Workspace.incognitoIcon {
        DewImage.symbol(.incognito).font(.system(size: 14)).foregroundColor(Color.primary.opacity(0.8))
          .padding(.trailing, -3)
      }
      Text(workspace.displayTitle)
        .font(.system(size: 15, weight: .semibold))
        .kerning(0.1)
        .foregroundColor(Color.primary.opacity(0.9))
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Metrics.tabPadding)
    .frame(height: Metrics.tabPillHeight)
  }
}

/// A native reference for the SwiftUI sidebar's named space, across the carousel's hosting boundary.
struct WorkspaceSidebarAnchor: NSViewRepresentable {
  let controller: WorkspaceRowController
  func makeNSView(context: Context) -> NSView {
    let view = WorkspaceSidebarAnchorView()
    controller.sidebarAnchor = view
    return view
  }
  func updateNSView(_ view: NSView, context: Context) { controller.sidebarAnchor = view }
}

private final class WorkspaceSidebarAnchorView: NSView {
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
