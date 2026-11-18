import AppKit
import DewCore
import SwiftUI

/// A page whose server sends nothing back (`SlowPage`, 2026-10-30), over the page's view in its
/// pane or mini-window. Once a navigation has committed nothing for `SlowPage.threshold`:
/// - a page that shows nothing yet says it in its empty area (1B): a flipping hourglass, "Still waiting for <host>…" and
///   two big buttons, Try Again and Stop; stopped, "Stopped loading <host>" and Try Again. The area keeps the pre-paint
///   cover's colour until a document commits;
/// - a page that's still showing (a link clicked on a loaded page, 13) isn't covered: the glass toast says the same, with
///   Try Again and Stop.
/// It goes the moment a document commits. Self-contained: the pane only places it (`PaneContent`, `MiniWindowRootView`).
struct SlowPageOverlay: View {
  let tab: BrowserTab
  /// The card's toolbar band: the message is centred in the page area under it.
  var topInset: CGFloat = 0
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  /// The wait (its pending navigation's start) whose toast this view put up, waiting or stopped, until it's dismissed
  /// here: a commit, another navigation or another page in the pane takes it away (it may have left on its own).
  @State private var toastFor: Date?

  private var live: TabLiveState { tab.liveState }
  private var toastID: String { "slowPage.\(tab.id.uuidString)" }

  var body: some View {
    let phase = live.slowPagePhase
    Color.clear
      .allowsHitTesting(false)
      .overlay {
        if live.slowPageKeepsAreaEmpty {
          ZStack {
            // The empty page area: the pre-paint cover's colour (`PaneContent`), also once Stop let the cover go.
            palette.titleBar.allowsHitTesting(false)
            if let record = phase.record, record.inPage {
              SlowPageMessage(tab: tab, record: record, stopped: phase.isStopped)
                .padding(.top, topInset)
                .transition(.opacity)
            }
          }
        }
      }
      .animationWrapper(.easeOut(duration: 0.18), value: phase)
      .task(id: live.navigationPendingSince) { await showWhenDue() }
      .onChange(of: phase, initial: true) { _, phase in syncToast(phase) }
      .onDisappear { if toastFor != nil { app.toasts.dismiss(id: toastID) } }
  }

  /// Records the wait once the pending navigation has committed nothing for the threshold (now if it's overdue).
  private func showWhenDue() async {
    guard let due = SlowPage.dueDate(pendingSince: live.navigationPendingSince) else { return }
    let wait = due.timeIntervalSinceNow + 0.05
    if wait > 0 {
      do { try await Task.sleep(for: .seconds(wait)) } catch { return }
    }
    live.showSlowPageIfDue(now: Date(), pendingURL: app.runtime.browser(for: tab)?.state.pendingNavigationURL ?? tab.url)
  }

  /// Over a page that's still showing, the wait is the glass toast (13): up while waiting, turned into "Stopped loading"
  /// (then it leaves like any toast, unless hovered), gone the moment the page commits, another navigation starts or
  /// another page shows here.
  private func syncToast(_ phase: SlowPage.Phase) {
    switch phase {
    case .waiting(let record) where !record.inPage:
      guard toastFor != record.since else { return }
      if toastFor != nil { app.toasts.dismiss(id: toastID) }
      app.toasts.post(Toast(id: toastID, title: SlowPage.waitingTitle(record.url), icon: "hourglass", iconColorRole: iconRole,
                            sticky: true, showsDismissButton: false,
                            action: tryAgainAction(record.url),
                            secondaryAction: Toast.Action(title: SlowPage.stopTitle, plain: true) { [app, tab] in app.runtime.stop(tab) }))
      toastFor = record.since
    case .stopped(let record) where !record.inPage:
      guard toastFor == record.since else { return }
      app.toasts.update(id: toastID) { toast in
        toast.title = SlowPage.stoppedTitle(record.url)
        toast.icon = "xmark"
        toast.secondaryAction = nil
        toast.sticky = false
      }  // still this view's: a commit or another page here takes it away
    default:
      guard toastFor != nil else { return }
      app.toasts.dismiss(id: toastID)
      toastFor = nil
    }
  }

  private var iconRole: Toast.IconColorRole { tab.displayInSideView ? .accentAlt : .accent }

  private func tryAgainAction(_ url: URL?) -> Toast.Action {
    Toast.Action(title: SlowPage.tryAgainTitle, plain: true) { [app, tab] in SlowPageMessage.tryAgain(tab, url: url, app: app) }
  }
}

private extension SlowPage.Phase {
  var isStopped: Bool { if case .stopped = self { return true } else { return false } }
}

/// The message in the empty page area (1B): the hourglass flipping (a stop's ✕ once stopped), the words in big type, and
/// the two big buttons side by side (Try Again, the main style; Stop, the cancel style).
private struct SlowPageMessage: View {
  let tab: BrowserTab
  let record: SlowPage.Record
  let stopped: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  /// The action buttons' cancel style (13 semibold, 12 / 15 padding, r8), its fill a step off the page area's colour
  /// (the design's `--hl` on `--zero`): the cancel style's own fill is a step off the frame's, which is glass here and
  /// left the button bare on the page area.
  private var cancelStyle: StandardButtonStyle {
    let colors = ActionButtonStyle.colors(for: .cancelAction, background: palette.titleBar, accent: palette.accent)
    return StandardButtonStyle(color: colors.background, hoveredColor: colors.hoveredBackground, radius: 8, scaleAmount: 0.98,
                               scaleStyle: .button, foregroundColor: colors.foreground, hoveredForegroundColor: colors.hoveredForeground,
                               font: .system(size: 13, weight: .semibold), horizontalPadding: 15, verticalPadding: 12)
  }

  var body: some View {
    VStack(spacing: 0) {
      SlowPageIcon(stopped: stopped, dark: colorScheme == .dark)
        .frame(width: 24, height: 24)
        .padding(.bottom, 14)
      Text(stopped ? SlowPage.stoppedTitle(record.url) : SlowPage.waitingTitle(record.url))
        .font(.system(size: 20, weight: .semibold))
        .tracking(-0.2)
        .foregroundStyle(Color.primary.opacity(0.9))
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.bottom, 20)
      HStack(spacing: 8) {
        Button(SlowPage.tryAgainTitle) { Self.tryAgain(tab, url: record.url, app: app) }
          .buttonStyle(.mainAction)
          .dewPointerStyle(.link)
          .accessibilityIdentifier("slowPage.tryAgain")
          .e2eFrame("slowPage.tryAgain.\(tab.id.uuidString)")
        if !stopped {
          Button(SlowPage.stopTitle) { app.runtime.stop(tab) }
            .buttonStyle(cancelStyle)
            .dewPointerStyle(.link)
            .accessibilityIdentifier("slowPage.stop")
            .e2eFrame("slowPage.stop.\(tab.id.uuidString)")
        }
      }
    }
    .padding(.horizontal, 20)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("content.slowPage")
    .e2eFrame("content.slowPage.\(tab.id.uuidString)")
  }

  /// Try Again: the address waited for, loaded again (the pending navigation, if any, gives way to it).
  static func tryAgain(_ tab: BrowserTab, url: URL?, app: AppState) {
    tab.liveState.slowPageRetried()
    if let url = url ?? tab.url { app.runtime.navigate(tab, to: url) } else { app.runtime.reload(tab) }
  }
}

/// The design's own glyphs (24 pt, its 16-unit paths at 1.45 strokes, the secondary colour): an hourglass that flips
/// over every 2.4 s, or a ✕. Core Animation: the flip runs in the render server, with no work on the main thread.
private struct SlowPageIcon: NSViewRepresentable {
  let stopped: Bool
  let dark: Bool
  @Environment(\.animationPolicy) private var animationPolicy

  func makeNSView(context: Context) -> SlowPageIconView { SlowPageIconView() }

  func updateNSView(_ view: SlowPageIconView, context: Context) {
    view.update(stopped: stopped, dark: dark,
                animates: animationPolicy.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }
}

final class SlowPageIconView: NSView {
  private let shape = CAShapeLayer()
  private var stopped: Bool?
  private var animates = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    shape.fillColor = nil
    shape.lineWidth = 1.45 * 1.5
    shape.lineCap = .round
    shape.lineJoin = .round
    layer?.addSublayer(shape)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shape.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
    shape.position = CGPoint(x: bounds.midX, y: bounds.midY)  // it turns about its centre
    CATransaction.commit()
  }

  func update(stopped: Bool, dark: Bool, animates: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shape.strokeColor = (dark ? NSColor(white: 1, alpha: 0.55) : NSColor(white: 0, alpha: 0.5)).cgColor
    if self.stopped != stopped {
      shape.path = stopped ? Self.cross : Self.hourglass
    }
    CATransaction.commit()
    let flips = !stopped && animates
    if self.stopped != stopped || self.animates != flips {
      shape.removeAnimation(forKey: "flip")
      if flips { shape.add(Self.flip(), forKey: "flip") }
    }
    self.stopped = stopped
    self.animates = flips
  }

  /// Held for 70 % of 2.4 s, turned over (clockwise) by 85 %, held again; the glyph is the same upside down, so the
  /// restart doesn't show.
  private static func flip() -> CAKeyframeAnimation {
    let a = CAKeyframeAnimation(keyPath: "transform.rotation.z")
    a.values = [0, 0, -CGFloat.pi, -CGFloat.pi]
    a.keyTimes = [0, 0.7, 0.85, 1]
    a.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear)]
    // motion: as designed — a loop while the page is slow (its period isn't a move)
    a.duration = 2.4
    a.repeatCount = .infinity
    a.isRemovedOnCompletion = false
    return a
  }

  /// A point of the design's 16-unit square (y down) in the 24 pt layer (y up).
  private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * 1.5, y: (16 - y) * 1.5) }

  private static let hourglass: CGPath = {
    let path = CGMutablePath()
    path.move(to: p(4.25, 1.9)); path.addLine(to: p(11.75, 1.9))
    path.move(to: p(4.25, 14.1)); path.addLine(to: p(11.75, 14.1))
    path.move(to: p(5.1, 1.9))
    path.addCurve(to: p(10.9, 8), control1: p(5.1, 5), control2: p(10.9, 5.4))
    path.addCurve(to: p(5.1, 14.1), control1: p(10.9, 10.6), control2: p(5.1, 11))
    path.move(to: p(10.9, 1.9))
    path.addCurve(to: p(5.1, 8), control1: p(10.9, 5), control2: p(5.1, 5.4))
    path.addCurve(to: p(10.9, 14.1), control1: p(5.1, 10.6), control2: p(10.9, 11))
    return path
  }()

  private static let cross: CGPath = {
    let path = CGMutablePath()
    path.move(to: p(4.3, 4.3)); path.addLine(to: p(11.7, 11.7))
    path.move(to: p(11.7, 4.3)); path.addLine(to: p(4.3, 11.7))
    return path
  }()
}
