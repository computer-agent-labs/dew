import AppKit
import DewCore

/// "Still waiting for <host>…" (Content/Feedback/SlowPageOverlay.swift's `SlowPageOverlay`, in AppKit): once a navigation
/// has committed nothing for 20 s, the page area stays the pre-paint cover's colour and, for a page of its own, says so in
/// the middle with Try Again and Stop (the hourglass, 20 pt semibold title; fading on 0.18 s ease-out); a page that keeps
/// what it showed gets a sticky toast instead, which turns into "Stopped loading …" after Stop.
@MainActor
final class TwinSlowPageOverlay: NSView {
  private let app: AppState
  let tab: BrowserTab
  private let icon = SlowPageIconView()
  private let title = TwinWrapLabel(wrappingLabelWithString: "")
  private var tryAgain: TwinPromptCard.ActionButton?
  private var stop: TwinPromptCard.ActionButton?
  private var message: NSView?
  private var toastFor: Date?
  private var dueTimer: Timer?
  private var observation: TwinObservation?
  private var shownPhase: SlowPage.Phase?

  private var live: TabLiveState { tab.liveState }
  private var toastID: String { "slowPage.\(tab.id.uuidString)" }

  init(app: AppState, tab: BrowserTab) {
    self.app = app
    self.tab = tab
    super.init(frame: .zero)
    wantsLayer = true
    title.font = .systemFont(ofSize: 20, weight: .semibold)
    title.alignment = .center
    title.maximumNumberOfLines = 2
    // Value-compared: a write of the same (a load report rewriting the load state, a palette update with the same title
    // bar) refreshes nothing; a real change refreshes, and it fades only when the phase changed (`refresh`).
    var pending = live.navigationPendingSince
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in
      guard let self else { return }
      if self.live.navigationPendingSince != pending {
        pending = self.live.navigationPendingSince
        self.scheduleDue()
      }
      self.refresh(animated: true)
    })
    scheduleDue()
    refresh(animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Exactly what `refresh` and `scheduleDue` read from the state, compared as a whole.
  private func readShown() -> TwinReads {
    var r = TwinReads()
    r.add(live.slowPagePhase)
    r.add(live.slowPageKeepsAreaEmpty)
    r.add(live.navigationPendingSince)
    r.add(app.palette.titleBar)
    return r
  }

  override var isFlipped: Bool { true }

  /// Not taking clicks where there's nothing (the page under it gets them).
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard live.slowPageKeepsAreaEmpty else { return nil }
    return super.hitTest(point)
  }

  /// Gone with the view: its toast too.
  override func removeFromSuperview() {
    dueTimer?.invalidate()
    dueTimer = nil
    observation?.cancel()
    if toastFor != nil { app.toasts.dismiss(id: toastID) }
    toastFor = nil
    super.removeFromSuperview()
  }

  /// `.task(id: navigationPendingSince)`: shows it when it's due.
  private func scheduleDue() {
    dueTimer?.invalidate()
    dueTimer = nil
    guard let when = SlowPage.dueDate(pendingSince: live.navigationPendingSince) else { return }
    let wait = max(0, when.timeIntervalSinceNow + 0.05)
    dueTimer = Timer.scheduledTimer(timeInterval: wait, target: self, selector: #selector(due), userInfo: nil, repeats: false)
  }

  @objc private func due() {
    live.showSlowPageIfDue(now: Date(), pendingURL: app.runtime.browser(for: tab)?.state.pendingNavigationURL ?? tab.url)
  }

  private func refresh(animated: Bool) {
    let phase = live.slowPagePhase
    syncToast(phase)
    let changed = shownPhase != phase
    shownPhase = phase
    let empty = live.slowPageKeepsAreaEmpty
    let motion = animated && changed ? AnimationPolicy.app(.easeOut(duration: 0.18)) : nil
    layer?.backgroundColor = empty ? app.palette.titleBar.cgColor(in: effectiveAppearance) : nil
    if empty, let record = phase.record, record.inPage {
      let stopped = phase.isStoppedPhase
      if message == nil || changed {
        message?.removeFromSuperview()
        message = buildMessage(record: record, stopped: stopped)
        if let message {
          addSubview(message)
          message.wantsLayer = true
          if motion != nil {
            message.layer?.opacity = 0
            TwinLayerMotion.set(message.layer!, "opacity", to: 1, animation: motion)
          }
        }
      }
    } else if let message {
      self.message = nil
      if let motion, let layer = message.layer {
        CATransaction.begin()
        CATransaction.setCompletionBlock { message.removeFromSuperview() }
        TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
        CATransaction.commit()
      } else {
        message.removeFromSuperview()
      }
    }
    needsLayout = true
  }

  private func buildMessage(record: SlowPage.Record, stopped: Bool) -> NSView {
    let box = TwinSettingsPage.Flipped()
    box.addSubview(icon)
    icon.update(stopped: stopped, dark: ColorMath.isDark(effectiveAppearance),
                animates: app.preferences.enableAnimations && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    title.attributedStringValue = NSAttributedString(string: stopped ? SlowPage.stoppedTitle(record.url) : SlowPage.waitingTitle(record.url),
                                                     attributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .kern: -0.2])
    box.addSubview(title)
    let url = record.url
    let again = TwinPromptCard.ActionButton(app: app, spec: .init(title: SlowPage.tryAgainTitle, role: .mainAction, testID: "slowPage.tryAgain",
                                                                    shortcutEnabled: false) { [weak self] in
      guard let self else { return }
      Self.tryAgain(self.tab, url: url, app: self.app)
    })
    E2EViewFramesTwin.tag(again, "slowPage.tryAgain.\(tab.id.uuidString)")
    box.addSubview(again)
    tryAgain = again
    stop = nil
    if !stopped {
      let s = TwinPromptCard.ActionButton(app: app, spec: .init(title: SlowPage.stopTitle, role: .cancelAction, testID: "slowPage.stop",
                                                                  shortcutEnabled: false) { [weak self] in
        guard let self else { return }
        self.app.runtime.stop(self.tab)
      })
      E2EViewFramesTwin.tag(s, "slowPage.stop.\(tab.id.uuidString)")
      box.addSubview(s)
      stop = s
    }
    box.setAccessibilityIdentifier("content.slowPage")
    E2EViewFramesTwin.tag(box, "content.slowPage.\(tab.id.uuidString)")
    return box
  }

  static func tryAgain(_ tab: BrowserTab, url: URL?, app: AppState) {
    tab.liveState.slowPageRetried()
    if let url = url ?? tab.url { app.runtime.navigate(tab, to: url) } else { app.runtime.reload(tab) }
  }

  private func syncToast(_ phase: SlowPage.Phase) {
    switch phase {
    case .waiting(let record) where !record.inPage:
      guard toastFor != record.since else { return }
      if toastFor != nil { app.toasts.dismiss(id: toastID) }
      let tab = self.tab, app = self.app, url = record.url
      app.toasts.post(Toast(id: toastID, title: SlowPage.waitingTitle(record.url), icon: "hourglass",
                            iconColorRole: tab.displayInSideView ? .accentAlt : .accent, sticky: true, showsDismissButton: false,
                            action: Toast.Action(title: SlowPage.tryAgainTitle, plain: true) { Self.tryAgain(tab, url: url, app: app) },
                            secondaryAction: Toast.Action(title: SlowPage.stopTitle, plain: true) { app.runtime.stop(tab) }))
      toastFor = record.since
    case .stopped(let record) where !record.inPage:
      guard toastFor == record.since else { return }
      app.toasts.update(id: toastID) { toast in
        toast.title = SlowPage.stoppedTitle(record.url)
        toast.icon = "xmark"
        toast.secondaryAction = nil
        toast.sticky = false
      }
    default:
      guard toastFor != nil else { return }
      app.toasts.dismiss(id: toastID)
      toastFor = nil
    }
  }

  /// The message in the middle of the area below `topInset` (the band), 20 pt in.
  var topInset: CGFloat = 0 { didSet { if topInset != oldValue { needsLayout = true } } }

  override func layout() {
    super.layout()
    guard let message else { return }
    message.frame = CGRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
    let w = message.bounds.width - 40
    title.textColor = NSColor.labelColor.opacity(0.9)
    let th = ceil(title.sizeThatFits(NSSize(width: w + 4, height: .greatestFiniteMagnitude)).height)
    let bh = TwinPromptCard.ActionButton.height
    let total = 24 + 14 + th + 20 + bh
    var y = (message.bounds.height - total) / 2
    icon.frame = CGRect(x: (message.bounds.width - 24) / 2, y: y, width: 24, height: 24)
    y += 24 + 14
    title.frame = CGRect(x: 20 - 2, y: y, width: w + 4, height: th)
    y += th + 20
    let bl = TwinLabel(labelWithString: "")
    bl.font = .systemFont(ofSize: 13, weight: .semibold)
    func width(_ s: String) -> CGFloat { bl.stringValue = s; return bl.intrinsicContentSize.width - 4 + 30 }
    let aw = width(SlowPage.tryAgainTitle)
    let sw = stop == nil ? 0 : width(SlowPage.stopTitle)
    let row = aw + (stop == nil ? 0 : 8 + sw)
    var x = (message.bounds.width - row) / 2
    tryAgain?.frame = CGRect(x: x, y: y, width: aw, height: bh)
    x += aw + 8
    stop?.frame = CGRect(x: x, y: y, width: sw, height: bh)
  }
}

private extension SlowPage.Phase {
  var isStoppedPhase: Bool { if case .stopped = self { return true } else { return false } }
}
