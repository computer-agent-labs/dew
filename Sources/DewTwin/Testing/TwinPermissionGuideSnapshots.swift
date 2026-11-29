#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The scenario runner's snapshots of the permission guide (Testing/DevTools/PermissionGuideSnapshots.swift): the twin's.
/// The setup's (Testing/DevTools/SetupSnapshots.swift) is today's own: it names only code both apps compile.
typealias PermissionGuideSnapshots = TwinPermissionGuideSnapshots

/// UI scenarios `guide…` (Testing/DevTools/PermissionGuideSnapshots.swift's `PermissionGuideSnapshots`, in AppKit): the
/// permission guide's strip (`PermissionGuide`) in each of its states, docked to a stand-in for System Settings' window
/// drawn by Dew itself (a capture of the real one needs Screen Recording and, on macOS 26, its "bypass the private window
/// picker" alert). Each writes `<name>-docked.png`, composed from Dew's own two windows, and `<name>-guide.png`, the strip
/// alone. The same API as today's, so the scenario runner calls it unchanged.
@MainActor
enum TwinPermissionGuideSnapshots {
  static func run(_ request: PermissionGuide.Request, phase: PermissionGuide.Phase, settingsGone: Bool = false,
                  waitingInDew: Bool = false, asksForLater: Bool = false, pane: StandInPane, atScreenBottom: Bool = false,
                  name: String, dir: URL) async {
    let standIn = standInWindow(pane: pane, atScreenBottom: atScreenBottom)
    defer { standIn.orderOut(nil) }
    // Settings closed, or the user back in Dew: the strip on its own.
    let alone = settingsGone || waitingInDew
    PermissionGuide.shared.preview(request, phase: phase, settingsGone: settingsGone, waitingInDew: waitingInDew,
                                   asksForLater: asksForLater, settingsFrame: alone ? nil : standIn.frame)
    // The dock's spring, the check's burst.
    try? await Task.sleep(for: .milliseconds(1400))
    guard let strip = PermissionGuide.shared.window else { return }
    WindowSnapshot.write(window: strip, to: dir.appendingPathComponent("\(name)-guide.png"))
    if !alone { compose([standIn, strip], to: dir.appendingPathComponent("\(name)-docked.png")) }
  }

  /// Dew's windows `windows` (back to front) drawn where they are on screen, on a plain backdrop with a margin.
  static func compose(_ windows: [NSWindow], to url: URL) {
    let union = windows.map(\.frame).reduce(NSRect.null) { $0.union($1) }.insetBy(dx: -28, dy: -28)
    let scale: CGFloat = 2
    let size = NSSize(width: union.width * scale, height: union.height * scale)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                     bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor(calibratedRed: 0.86, green: 0.83, blue: 0.93, alpha: 1).setFill()   // the Mac's purple wallpaper, roughly
    NSRect(origin: .zero, size: size).fill()
    for window in windows {
      window.displayIfNeeded()
      guard let image = WindowSnapshot.image(of: window) else { continue }
      let frame = window.frame
      let rect = NSRect(x: (frame.minX - union.minX) * scale, y: (frame.minY - union.minY) * scale, width: frame.width * scale,
                        height: frame.height * scale)
      context.cgContext.draw(image, in: rect)
    }
    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
  }

  enum StandInPane { case camera, fullDiskAccess, screenRecording, accessibility, filesAndFolders }

  /// A window the size of System Settings' (macOS 26, 715 × 620), drawn like it: the sidebar, the pane's title and its
  /// list, Dew's switch off. A stand-in only: the snapshots are labelled so. Near the screen's top, with room below for
  /// the strip; `atScreenBottom`: 60 pt above the Dock, short of it.
  static func standInWindow(pane: StandInPane, atScreenBottom: Bool = false) -> NSWindow {
    let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let frame = NSRect(x: screen.minX + 80, y: atScreenBottom ? screen.minY + 60 : screen.maxY - 660, width: 715, height: 620)
    let window = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    window.contentView = TwinStandInSettingsView(pane: pane)
    window.setFrame(frame, display: true)
    window.orderFrontRegardless()
    return window
  }
}

/// The stand-in System Settings window's content (PermissionGuideSnapshots.swift's `StandInSettingsView`, in AppKit): a
/// 230 pt sidebar (its search field, eight panes with Privacy & Security picked, on primary 4 % r14, 8 pt in), then the
/// pane, 20 pt in: its title (15 pt semibold, 14 pt down), a line of grey (11.5 pt), the apps' list on primary 4 % (r10):
/// each row its icon (20 pt), name (12.5 pt) and a switch (Dew's off), 10 × 8 pt in; "+ −" under the lists that take a
/// drop. "stand-in for System Settings" (9 pt, tertiary) in the bottom right corner, 6 pt in.
@MainActor
final class TwinStandInSettingsView: NSView {
  let pane: TwinPermissionGuideSnapshots.StandInPane
  private let sidebarCard = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let searchBox = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let searchGlyph = TwinSetupLayers.quiet(TwinStillLayer())
  private let searchLabel = TwinLabel(labelWithString: "Search")
  private var sidebarRows: [(label: NSTextField, fill: CAShapeLayer)] = []
  private let title = TwinLabel(labelWithString: "")
  private let caption = TwinLabel(labelWithString: "")
  private let listCard = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private var rows: [(icon: CALayer, label: NSTextField, track: CAShapeLayer, knob: CAShapeLayer, dew: Bool)] = []
  private let plusMinus = TwinLabel(labelWithString: "+   −")
  private let note = TwinLabel(labelWithString: "stand-in for System Settings")

  private static let panes = ["Wi-Fi", "Bluetooth", "Network", "General", "Appearance", "Privacy & Security", "Desktop & Dock", "Displays"]

  private var paneTitle: String {
    switch pane {
    case .camera: return "Camera"
    case .fullDiskAccess: return "Full Disk Access"
    case .screenRecording: return "Screen & System Audio Recording"
    case .accessibility: return "Accessibility"
    case .filesAndFolders: return "Files & Folders"
    }
  }

  private var appRows: [(String, String)] {
    switch pane {
    case .camera: return [("Dew", "dew"), ("FaceTime", "video.fill"), ("zoom.us", "video.circle.fill")]
    case .fullDiskAccess: return [("Terminal", "terminal.fill"), ("Backup Helper", "externaldrive.fill")]
    case .screenRecording: return [("zoom.us", "video.circle.fill")]
    case .accessibility: return [("Terminal", "terminal.fill")]
    case .filesAndFolders: return [("Dew", "dew"), ("Google Chrome", "globe")]
    }
  }

  private var showsPlusMinus: Bool { pane == .fullDiskAccess || pane == .screenRecording || pane == .accessibility }

  init(pane: TwinPermissionGuideSnapshots.StandInPane) {
    self.pane = pane
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(sidebarCard)
    layer?.addSublayer(searchBox)
    layer?.addSublayer(searchGlyph)
    searchLabel.font = .systemFont(ofSize: 12)
    searchLabel.textColor = .secondaryLabelColor
    addSubview(searchLabel)
    for name in Self.panes {
      let label = TwinLabel(labelWithString: name)
      label.font = .systemFont(ofSize: 12.5)
      label.textColor = name == "Privacy & Security" ? .white : .labelColor
      let fill = TwinSetupLayers.quiet(TwinStillShapeLayer())
      layer?.addSublayer(fill)
      addSubview(label)
      sidebarRows.append((label, fill))
    }
    title.stringValue = paneTitle
    title.font = .systemFont(ofSize: 15, weight: .semibold)
    addSubview(title)
    caption.stringValue = pane == .accessibility ? "Allow the applications below to control your computer."
      : "Allow the applications below to access your \(paneTitle.lowercased())."
    caption.font = .systemFont(ofSize: 11.5)
    caption.textColor = .secondaryLabelColor
    caption.lineBreakMode = .byTruncatingTail
    addSubview(caption)
    layer?.addSublayer(listCard)
    for row in appRows {
      let icon = TwinSetupLayers.quiet(TwinStillLayer())
      let label = TwinLabel(labelWithString: row.0)
      label.font = .systemFont(ofSize: 12.5)
      let track = TwinSetupLayers.quiet(TwinStillShapeLayer())
      let knob = TwinSetupLayers.quiet(TwinStillShapeLayer())
      for l in [icon, track, knob] as [CALayer] { layer?.addSublayer(l) }
      addSubview(label)
      rows.append((icon, label, track, knob, row.1 == "dew"))
    }
    plusMinus.font = .systemFont(ofSize: 13)
    plusMinus.textColor = .secondaryLabelColor
    plusMinus.isHidden = !showsPlusMinus
    addSubview(plusMinus)
    note.font = .systemFont(ofSize: 9)
    note.textColor = .tertiaryLabelColor
    addSubview(note)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor(in: appearance)
    // The sidebar: 230 pt, its card 8 pt in.
    let sidebar = CGRect(x: 0, y: 0, width: 230, height: bounds.height)
    let card = sidebar.insetBy(dx: 8, dy: 8)
    sidebarCard.path = TwinShapes.circular(card, radius: 14)
    sidebarCard.fillColor = NSColor.labelColor.opacity(0.04).cgColor(in: appearance)
    let inner = sidebar.insetBy(dx: 12, dy: 0)
    var y: CGFloat = 44
    let search = CGRect(x: inner.minX, y: y, width: inner.width, height: 26)
    searchBox.path = TwinShapes.circular(search, radius: 8)
    searchBox.fillColor = NSColor.labelColor.opacity(0.06).cgColor(in: appearance)
    var x = search.minX + 8
    if let g = TwinSymbols.image("magnifyingglass", pointSize: 12, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
      g.apply(to: searchGlyph)
      searchGlyph.frame = CGRect(x: x, y: search.midY - g.size.height / 2, width: g.size.width, height: g.size.height)
      x += g.size.width + 5
    }
    let ss = searchLabel.intrinsicContentSize
    searchLabel.frame = CGRect(x: x - 2, y: search.midY - ss.height / 2, width: ss.width, height: ss.height)
    y = search.maxY + 10
    for (k, row) in sidebarRows.enumerated() {
      let ls = row.label.intrinsicContentSize
      let box = CGRect(x: inner.minX, y: y, width: inner.width, height: ls.height + 6)
      row.fill.path = TwinShapes.circular(box, radius: 6)
      row.fill.fillColor = (Self.panes[k] == "Privacy & Security" ? NSColor.controlAccentColor : .clear).cgColor(in: appearance)
      row.label.frame = CGRect(x: box.minX + 6 - 2, y: box.minY + 3, width: ls.width, height: ls.height)
      y = box.maxY + 10
    }
    // The pane, 20 pt in.
    let left = sidebar.maxX + 20
    let width = bounds.width - left - 20
    y = 14
    let ts = title.intrinsicContentSize
    title.frame = CGRect(x: left - 2, y: y, width: min(ts.width, width + 4), height: ts.height)
    y += ts.height + 12
    let cs = caption.intrinsicContentSize
    caption.frame = CGRect(x: left - 2, y: y, width: min(cs.width, width + 4), height: cs.height)
    y += cs.height + 12
    let listTop = y
    for row in rows {
      let ls = row.label.intrinsicContentSize
      let h = max(20, ls.height) + 16
      let mid = y + h / 2
      var rx = left + 10
      if row.dew {
        let image = NSApp.applicationIconImage ?? NSImage()
        TwinSymbols.clear(row.icon); row.icon.contents = image.layerContents(forContentsScale: scale)
        row.icon.contentsGravity = .resizeAspect
        row.icon.frame = CGRect(x: rx, y: mid - 10, width: 20, height: 20)
      } else if let index = rows.firstIndex(where: { $0.label === row.label }),
                let g = TwinSymbols.image(appRows[index].1, pointSize: 13, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        g.apply(to: row.icon)
        row.icon.frame = CGRect(x: rx + (20 - g.size.width) / 2, y: mid - g.size.height / 2, width: g.size.width, height: g.size.height)
      }
      rx += 20 + 8
      row.label.frame = CGRect(x: rx - 2, y: mid - ls.height / 2, width: ls.width, height: ls.height)
      let trackRect = CGRect(x: left + width - 10 - 30, y: mid - 9, width: 30, height: 18)
      row.track.path = CGPath(roundedRect: trackRect, cornerWidth: 9, cornerHeight: 9, transform: nil)
      row.track.fillColor = (row.dew ? NSColor.labelColor.opacity(0.15) : NSColor.controlAccentColor).cgColor(in: appearance)
      let knobRect = CGRect(x: row.dew ? trackRect.minX + 2 : trackRect.maxX - 2 - 14, y: trackRect.minY + 2, width: 14, height: 14)
      row.knob.path = CGPath(ellipseIn: knobRect, transform: nil)
      row.knob.fillColor = NSColor.white.cgColor
      y += h
    }
    if showsPlusMinus {
      let ps = plusMinus.intrinsicContentSize
      plusMinus.frame = CGRect(x: left + 10 - 2, y: y + 5, width: ps.width, height: ps.height)
      y += ps.height + 10
    }
    listCard.path = TwinShapes.circular(CGRect(x: left, y: listTop, width: width, height: y - listTop), radius: 10)
    listCard.fillColor = NSColor.labelColor.opacity(0.04).cgColor(in: appearance)
    let ns = note.intrinsicContentSize
    note.frame = CGRect(x: bounds.width - 6 - ns.width + 2, y: bounds.height - 6 - ns.height, width: ns.width, height: ns.height)
  }
}
