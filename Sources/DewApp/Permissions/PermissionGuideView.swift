import AppKit
import DewCore
import SwiftUI

/// The strip docked below System Settings' window (`PermissionGuide`; over its bottom when the screen is short of
/// room), as Codex's: a ‹ back to Dew (only while guiding in System Settings), one line — "↑ Drag **Dew** to the list
/// above to allow **Camera**" — and under it a row like the list's own, Dew's icon and name, which is what the user
/// drags. A pane whose list only shows apps that asked (Camera, Microphone, Files & Folders) has the line alone,
/// pointing at the switch next to Dew. Follows the Mac's appearance, as System Settings does; Dew's accent only on the
/// arrow, the check and its burst, and the main button.
///
/// Motion (none of it with Reduce Motion but the fades): the strip springs up into place, the arrow nudges up now and
/// then, the row lifts to invite the drag (and under the pointer), and the grant turns the row's icon into a check with a
/// small burst in Dew's accent before Dew comes back.
struct PermissionGuideView: View {
  let guide: PermissionGuide
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var docked = false
  /// The arrow and Dew's icon in the row rise together, on one clock (`NudgingArrow.run`).
  @State private var nudged = false
  @State private var waitedLong = false

  private var accent: Color { palette?.accent ?? .accentMain }
  private var appName: String { PermissionGuideView.appName }
  static var appName: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
      ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Dew"
  }

  var body: some View {
    if let request = guide.request {
      let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
      // The ‹ on the row's middle (Codex's); a strip without the row: on its own middle.
      HStack(alignment: .dewRowMiddle, spacing: 10) {
        if showsBack { backButton }
        content(request)
      }
      // The same inset on both sides, with the ‹ or without it.
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .frame(width: guide.stripWidth, alignment: .leading)
      .background(shape.fill(Color(nsColor: .windowBackgroundColor)))
      .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
      .clipShape(shape)
      // Springs up into place as it docks.
      .offset(y: docked || reduceMotion ? 0 : 22)
      .opacity(docked ? 1 : 0)
      .onAppear {
        withAnimation(Motion.scaled(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.72))) { docked = true }
      }
      .task {
        guard !reduceMotion else { return }
        await NudgingArrow.run { nudged = $0 }
      }
      .task(id: request.permission) {
        waitedLong = false
        // A grant macOS may hold back until Dew restarts (Full Disk Access, now and then): after a while, offer it.
        try? await Task.sleep(nanoseconds: 15_000_000_000)
        waitedLong = true
      }
      .accessibilityIdentifier("permissionGuide")
    }
  }

  /// The ‹ only while guiding in System Settings: a strip with its own "Not now" or "Later" (Settings closed, the user
  /// back in Dew, a reopen to go) would have two buttons doing the same.
  private var showsBack: Bool {
    switch guide.phase {
    case .granted: return true
    case .needsRelaunch: return false
    case .waiting: return !(guide.settingsGone || guide.waitingInDew)
    }
  }

  /// Codex's ‹: back to Dew.
  private var backButton: some View {
    Button { guide.backToDew() } label: {
      Image(systemName: "chevron.left")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .background(Circle().fill(Color.primary.opacity(0.07)))
        .contentShape(Circle())
    }
    .buttonStyle(.dewPlain)
    .dewToolTip("Back to \(appName)")
    .accessibilityLabel("Back to \(appName)")
    .accessibilityIdentifier("permissionGuide.back")
    .e2eFrame("permissionGuide.backFrame")
  }

  @ViewBuilder private func content(_ request: PermissionGuide.Request) -> some View {
    let permission = request.permission
    VStack(alignment: .leading, spacing: 10) {
      switch guide.phase {
      case .granted:
        // macOS's own "Quit & Reopen" is up though Dew has it already: Later keeps the user where they were.
        line(icon: .check, text: guide.asksForLater ? "**\(permission.paneShortName)** is on. Click **Later**."
                                                    : "**\(permission.paneShortName)** is on.", step: request.step,
             overRow: permission.acceptsDrop)
        if permission.acceptsDrop { DewRow(appName: appName, accent: accent, state: .done) }
      case .needsRelaunch:
        line(icon: .check, text: "**\(permission.paneShortName)** is on. Reopen **\(appName)** to use it.", step: request.step)
        relaunchActions(permission)
      case .waiting:
        // System Settings closed, or back in Dew without the switch. Screen Recording and Full Disk Access turned on with
        // macOS's own "Later" are seen only by a reopened Dew: "isn't on yet", and the reopen from here too (System
        // Settings closed said "still off" and had no reopen).
        if guide.settingsGone || guide.waitingInDew {
          // Files & Folders names what the switch is for: reading the other browser's data.
          let stillOff = if case .filesAndFolders(let app) = permission {
            "**\(appName)** still can't read **\(app)**'s data."
          } else {
            "**\(permission.paneShortName)** is still off for **\(appName)**."
          }
          line(icon: nil, text: permission.macOSMayRelaunch ? "**\(permission.paneShortName)** isn't on yet." : stillOff,
               step: guide.settingsGone ? nil : request.step)
          actions(primary: ("Open System Settings", { guide.reopenSettings() }), secondary: ("Not now", { guide.cancel() }))
          // Turned on, but seen only by a reopened Dew (macOS's own "Later" chosen): the reopen from here too.
          if permission.macOSMayRelaunch {
            Button("Already on? Reopen \(appName)") { guide.relaunch() }
              .buttonStyle(.dewPlain)
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(accent)
              .e2eFrame("permissionGuide.relaunchFallbackFrame")
          }
        } else if permission.acceptsDrop {
          line(icon: .arrow, text: "Drag **\(appName)** to the list above to allow **\(permission.paneShortName)**", step: request.step,
               overRow: true)
          DewRow(appName: appName, accent: accent, state: .draggable, nudged: nudged)
          reopenFallback(permission)
        } else if case .filesAndFolders(let app) = permission {
          HStack(spacing: 10) {
            line(icon: .arrow, text: "Turn on **\(app)** under **\(appName)** above", step: request.step)
            Button("Done") { guide.returnToDew() }
              .buttonStyle(ActionButtonStyle(.mainAction))
              .fixedSize()
              .accessibilityIdentifier("permissionGuide.primary")
          }
        } else {
          line(icon: .arrow, text: "Turn on **\(appName)** in the list above to allow **\(permission.paneShortName)**", step: request.step)
        }
      }
    }
  }

  /// No line under the row, but a grant macOS hands over only after a restart may not show here at all (Full Disk
  /// Access now and then; Screen Recording where macOS reads it once per process): after a while, the reopen, under the
  /// row on its name's column.
  @ViewBuilder private func reopenFallback(_ permission: SystemPermission) -> some View {
    if waitedLong && permission.macOSMayRelaunch {
      Button("Already on? Reopen \(appName)") { guide.relaunch() }
        .buttonStyle(.dewPlain)
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(accent)
        .accessibilityIdentifier("permissionGuide.relaunchFallback")
        .padding(.leading, DewRowLayout.nameLeading)
    }
  }

  private enum LineIcon { case arrow, check }

  /// The arrow's and the check's size in the line.
  private static let lineIcon: CGFloat = 22

  /// "↑ Drag **Dew** to the list above to allow **Camera**", its step ("1 of 2") at the end. `overRow`: above `DewRow`,
  /// the arrow (or check) over the row's icon and the text on its name's column, as Codex's.
  private func line(icon: LineIcon?, text: String, step: (index: Int, count: Int)?, overRow: Bool = false) -> some View {
    let half = Self.lineIcon / 2
    return HStack(alignment: .center, spacing: overRow ? DewRowLayout.nameLeading - DewRowLayout.iconCentre - half : 9) {
      switch icon {
      case .arrow: NudgingArrow(accent: accent, reduceMotion: reduceMotion, raised: nudged)
      case .check: SuccessBadge(accent: accent, reduceMotion: reduceMotion, size: Self.lineIcon)
      case nil: EmptyView()
      }
      Text(.init(text))
        .font(.system(size: 13.5))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("permissionGuide.line")
      Spacer(minLength: 0)
      if let step {
        StepDots(index: step.index, count: step.count, accent: accent)
      }
    }
    .padding(.leading, overRow ? DewRowLayout.iconCentre - half : 0)
  }

  @ViewBuilder private func relaunchActions(_ permission: SystemPermission) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      actions(primary: ("Quit & Reopen", { guide.relaunch() }), secondary: ("Later", { guide.cancel() }))
      if permission == .screenRecording {
        Text("If macOS asks again, click **Allow**.")
          .font(.system(size: 11.5))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  /// Dew's action buttons (`ActionButtonStyle`), side by side across the strip's column, to the line's right edge (a
  /// narrower pair left a blank band after "Not now").
  private func actions(primary: (String, () -> Void), secondary: (String, () -> Void)?) -> some View {
    HStack(spacing: 8) {
      Button(action: primary.1) { Text(primary.0).lineLimit(1).frame(maxWidth: .infinity) }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .accessibilityIdentifier("permissionGuide.primary")
      if let secondary {
        Button(action: secondary.1) { Text(secondary.0).lineLimit(1).frame(maxWidth: .infinity) }
          .buttonStyle(QuietButtonStyle())
      }
    }
    .frame(maxWidth: .infinity)
  }
}

/// The secondary button beside Dew's main one (`ActionButtonStyle`'s size and type), tinted from the Mac's appearance
/// like the strip, not from Dew's theme (whose surfaces don't match System Settings').
private struct QuietButtonStyle: ButtonStyle {
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 15)
      .padding(.vertical, 12)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.1 : 0.07)))
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .contentShape(Rectangle())
      // Pointer action: none — the hover look
      .onHover { hovering = $0 }
      .dewButtonPointer()
  }
}

private extension SystemPermission {
  /// The pane's name in the strip's line ("to allow **Screen Recording**").
  var paneShortName: String {
    switch self {
    case .screenRecording: return "Screen Recording"
    default: return paneName
    }
  }
}

/// The arrow pointing up at the list, a filled block arrow in Dew's accent as Codex's, rising toward it now and then to
/// draw the eye there (down: at what's below it, sinking toward it). Also on Safari's folder panel
/// (`ImportFolderGuideView`). 22 pt wide, as the strip's line places it.
struct NudgingArrow: View {
  let accent: Color
  let reduceMotion: Bool
  var pointsDown = false
  /// Risen, on a clock the caller shares with what rises with it (the strip: Dew's icon in the row); nil: its own.
  var raised: Bool?
  @State private var ownRaised = false

  /// How far it rises (Dew's icon in the strip's row rises as far, as one motion), how long each way (eased, no
  /// bounce), and the rest between: one rise every 3 s as it plays, calm. Each stroke plays at the app's animation
  /// speed (`Motion.duration`: 0.45 s designed, about 0.34 s), the rest as is.
  static let rise: CGFloat = 4
  static let stroke: Double = 0.45
  static let rest: Double = 2.3

  var body: some View {
    Image(systemName: pointsDown ? "arrowshape.down.fill" : "arrowshape.up.fill")
      .font(.system(size: 19, weight: .semibold))
      .foregroundStyle(accent)
      .frame(width: 22, height: 24)
      .accessibilityHidden(true)  // the line beside it says what to do
      .offset(y: (raised ?? ownRaised) ? (pointsDown ? Self.rise : -Self.rise) : 0)
      .task {
        guard raised == nil, !reduceMotion else { return }
        await Self.run { ownRaised = $0 }
      }
  }

  /// The clock: a rise and a fall, eased, after each rest, until cancelled; `set` moves what rises.
  @MainActor
  static func run(_ set: @escaping @MainActor (Bool) -> Void) async {
    while !Task.isCancelled {
      // motion: as designed — the rest between rises is the loop's; each rise and fall is at the app's length
      try? await Task.sleep(for: .seconds(rest))
      withAnimation(Motion.scaled(.easeInOut(duration: stroke))) { set(true) }
      try? await Task.sleep(for: .seconds(Motion.duration(stroke)))
      withAnimation(Motion.scaled(.easeInOut(duration: stroke))) { set(false) }
      try? await Task.sleep(for: .seconds(Motion.duration(stroke)))
    }
  }
}

/// The check in Dew's accent, popping in with a small burst around it.
struct SuccessBadge: View {
  let accent: Color
  let reduceMotion: Bool
  var size: CGFloat = 22
  @State private var shown = false
  @State private var burst = false

  var body: some View {
    ZStack {
      if !reduceMotion {
        ForEach(0..<10, id: \.self) { i in
          let angle = Double(i) / 10 * 2 * .pi
          let reach = burst ? size * 1.05 : size * 0.3
          Circle()
            .fill(i.isMultiple(of: 2) ? accent : accent.opacity(0.6))
            .frame(width: i.isMultiple(of: 2) ? 4 : 3, height: i.isMultiple(of: 2) ? 4 : 3)
            .offset(x: cos(angle) * reach, y: sin(angle) * reach)
            .opacity(burst ? 0 : (shown ? 1 : 0))
        }
      }
      Image(systemName: "checkmark")
        .font(.system(size: size * 0.5, weight: .heavy))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(Circle().fill(accent))
        .accessibilityHidden(true)
        .scaleEffect(shown || reduceMotion ? 1 : 0.3)
        .opacity(shown ? 1 : 0)
    }
    .frame(width: size, height: size)
    .onAppear {
      withAnimation(Motion.scaled(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.55))) { shown = true }
      guard !reduceMotion else { return }
      withAnimation(Motion.scaled(.easeOut(duration: 0.65).delay(0.06))) { burst = true }
    }
    .accessibilityIdentifier("permissionGuide.check")
  }
}

/// "1 of 2", HeyClicky's notch card's way: the count and a dot per switch (or per Safari folder).
struct StepDots: View {
  let index: Int
  let count: Int
  let accent: Color

  var body: some View {
    HStack(spacing: 6) {
      Text("\(index) of \(count)")
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(.secondary)
        .monospacedDigit()
      HStack(spacing: 3) {
        ForEach(1...max(count, 1), id: \.self) { i in
          Capsule()
            .fill(i <= index ? accent : Color.primary.opacity(0.15))
            .frame(width: i == index ? 12 : 5, height: 5)
        }
      }
    }
    .fixedSize()
    .accessibilityIdentifier("permissionGuide.step")
  }
}

/// `DewRow`'s layout, which the strip's line (and the reopen under the row) follow (`line(…overRow:)`): Codex's
/// proportions, the icon filling most of the row's height near its leading edge. An app icon's artwork is about 80 % of
/// its frame, so a 32 pt icon 6 pt in shows about 26 pt of it, from about 9 pt in, in the 42 pt row.
enum DewRowLayout {
  static let padding: CGFloat = 6
  static let iconSize: CGFloat = 32
  static let iconSpacing: CGFloat = 10
  static let height: CGFloat = 42
  /// The icon's centre and the name's leading edge, from the row's.
  static var iconCentre: CGFloat { padding + iconSize / 2 }
  static var nameLeading: CGFloat { padding + iconSize + iconSpacing }
}

extension VerticalAlignment {
  /// The middle of the strip's `DewRow`, for the ‹ beside it; a strip without the row: its own middle.
  private enum DewRowMiddle: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
  }
  static let dewRowMiddle = VerticalAlignment(DewRowMiddle.self)
}

/// A row like System Settings' list rows — Dew's icon and name — which the user drags into the list above (Finder's
/// drag of the app). Its icon rises with the strip's arrow (`nudged`), the row lifts under the pointer to invite the drag,
/// and with the grant its icon gets the check.
private struct DewRow: View {
  enum Mode { case draggable, done }
  let appName: String
  let accent: Color
  let state: Mode
  /// Risen with the strip's arrow (the icon only, inside the row).
  var nudged = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false
  @State private var dragging = false

  private var lifted: Bool { state == .draggable && !dragging && hovering }

  /// The bundle's icon, drawn once into a fixed bitmap at Retina size. To SwiftUI a new image is new content, which it
  /// cross-fades inside an animation: an `NSImage` made at every update did that (the icon rising with the arrow
  /// shimmered and jumped instead of moving), and so did, now and then, Launch Services' icon finishing loading its
  /// sharper sizes after the first draw. A bitmap never changes.
  private static let appIcon: Image = {
    let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    var rect = NSRect(x: 0, y: 0, width: DewRowLayout.iconSize * 2, height: DewRowLayout.iconSize * 2)
    guard let bitmap = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return Image(nsImage: icon) }
    return Image(decorative: bitmap, scale: 2)
  }()

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    HStack(spacing: DewRowLayout.iconSpacing) {
      ZStack(alignment: .bottomTrailing) {
        // The bundle's icon, as System Settings' list shows Dew (not an App icon alternate on the Dock).
        Self.appIcon
          .resizable()
          .interpolation(.high)
          .frame(width: DewRowLayout.iconSize, height: DewRowLayout.iconSize)
          .offset(y: nudged && state == .draggable ? -NudgingArrow.rise : 0)
        if state == .done {
          SuccessBadge(accent: accent, reduceMotion: reduceMotion, size: 14)
            .offset(x: 4, y: 4)
        }
      }
      Text(appName)
        .font(.system(size: 13.5, weight: .medium))
      Spacer(minLength: 0)
    }
    .padding(.leading, DewRowLayout.padding)
    .padding(.trailing, 12)
    .frame(height: DewRowLayout.height)
    .alignmentGuide(.dewRowMiddle) { $0[VerticalAlignment.center] }
    .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
    .overlay(shape.strokeBorder(Color.primary.opacity(lifted ? 0.16 : 0.09), lineWidth: 1))
    .shadow(color: .black.opacity(lifted ? 0.16 : 0), radius: lifted ? 8 : 0, y: lifted ? 3 : 0)
    .scaleEffect(lifted && !reduceMotion ? 1.012 : 1)
    .offset(y: lifted && !reduceMotion ? -1.5 : 0)
    .opacity(dragging ? 0.45 : 1)
    .animation(Motion.scaled(.spring(response: 0.3, dampingFraction: 0.7)), value: lifted)
    .animation(Motion.scaled(.easeOut(duration: 0.15)), value: dragging)
    .overlay {
      if state == .draggable {
        AppDragSource(dragging: $dragging)
          .accessibilityIdentifier("permissionGuide.dragIcon")
      }
    }
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .dewToolTip("Drag into the list in System Settings")
  }
}

/// The row's drag: Dew itself (its bundle's file URL), the way Finder drags an app into a privacy list.
private struct AppDragSource: NSViewRepresentable {
  @Binding var dragging: Bool
  func makeNSView(context: Context) -> AppDragView {
    let view = AppDragView()
    view.onDragging = { dragging = $0 }
    return view
  }
  func updateNSView(_ nsView: AppDragView, context: Context) { nsView.onDragging = { dragging = $0 } }
}

final class AppDragView: NSView, NSDraggingSource {
  var onDragging: ((Bool) -> Void)?

  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  // Pointer action: permission-drag
  override func mouseDown(with event: NSEvent) {}

  // Pointer action: permission-drag
  override func mouseDragged(with event: NSEvent) {
    // As Finder writes an app it drags: the file URL, the old filenames list and the path (System Settings' lists take
    // a Finder-like drag most reliably — PermissionFlow, MIT).
    let url = Bundle.main.bundleURL
    let pasteboardItem = NSPasteboardItem()
    pasteboardItem.setString(url.absoluteString, forType: .fileURL)
    pasteboardItem.setPropertyList([url.path], forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
    pasteboardItem.setString(url.path, forType: .string)
    let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
    let point = convert(event.locationInWindow, from: nil)
    let side: CGFloat = 40
    item.setDraggingFrame(NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side),
                          contents: NSWorkspace.shared.icon(forFile: url.path))
    onDragging?(true)
    // Pointer action: permission-drag
    beginDraggingSession(with: [item], event: event, source: self)
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .link, .generic] : []
  }

  func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    onDragging?(false)
  }
}
