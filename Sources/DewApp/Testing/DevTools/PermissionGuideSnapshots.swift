#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

/// UI scenarios `guide…`: the permission guide's strip (`PermissionGuide`) in each of its states, docked to a stand-in for
/// System Settings' window drawn by Dew itself (a capture of the real one needs Screen Recording and, on macOS 26, its
/// "bypass the private window picker" alert; the E2E suite captures the real one where that's allowed). Each writes
/// `<name>-docked.png`, composed from Dew's own two windows, and `<name>-guide.png`, the strip alone.
@MainActor
enum PermissionGuideSnapshots {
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
    window.contentView = NSHostingView(rootView: StandInSettingsView(pane: pane))
    window.setFrame(frame, display: true)
    window.orderFrontRegardless()
    return window
  }
}

private struct StandInSettingsView: View {
  let pane: PermissionGuideSnapshots.StandInPane

  private var title: String {
    switch pane {
    case .camera: return "Camera"
    case .fullDiskAccess: return "Full Disk Access"
    case .screenRecording: return "Screen & System Audio Recording"
    case .accessibility: return "Accessibility"
    case .filesAndFolders: return "Files & Folders"
    }
  }

  private var rows: [(String, String)] {
    switch pane {
    case .camera: return [("Dew", "dew"), ("FaceTime", "video.fill"), ("zoom.us", "video.circle.fill")]
    case .fullDiskAccess: return [("Terminal", "terminal.fill"), ("Backup Helper", "externaldrive.fill")]
    case .screenRecording: return [("zoom.us", "video.circle.fill")]
    case .accessibility: return [("Terminal", "terminal.fill")]
    case .filesAndFolders: return [("Dew", "dew"), ("Google Chrome", "globe")]
    }
  }

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 10) {
        RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)).frame(height: 26).overlay(alignment: .leading) {
          Label("Search", systemImage: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 8)
        }
        ForEach(["Wi-Fi", "Bluetooth", "Network", "General", "Appearance", "Privacy & Security", "Desktop & Dock", "Displays"], id: \.self) {
          Text($0).font(.system(size: 12.5)).foregroundStyle($0 == "Privacy & Security" ? Color.white : .primary)
            .padding(.vertical, 3).padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill($0 == "Privacy & Security" ? Color.accentColor : .clear))
        }
        Spacer()
      }
      .padding(.top, 44)
      .padding(.horizontal, 12)
      .frame(width: 230)
      .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.04)).padding(8))
      VStack(alignment: .leading, spacing: 12) {
        Text(title).font(.system(size: 15, weight: .semibold)).padding(.top, 14)
        Text(pane == .accessibility ? "Allow the applications below to control your computer."
             : "Allow the applications below to access your \(title.lowercased()).").font(.system(size: 11.5)).foregroundStyle(.secondary)
        VStack(spacing: 0) {
          ForEach(rows, id: \.0) { row in
            HStack(spacing: 8) {
              if row.1 == "dew" {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 20, height: 20)
              } else {
                Image(systemName: row.1).frame(width: 20, height: 20).foregroundStyle(.secondary)
              }
              Text(row.0).font(.system(size: 12.5))
              Spacer()
              Capsule().fill(row.0 == "Dew" ? Color.primary.opacity(0.15) : Color.accentColor).frame(width: 30, height: 18)
                .overlay(alignment: row.0 == "Dew" ? .leading : .trailing) { Circle().fill(.white).padding(2) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
          }
          if pane == .fullDiskAccess || pane == .screenRecording || pane == .accessibility {
            HStack { Text("+   −").font(.system(size: 13)).foregroundStyle(.secondary); Spacer() }.padding(.horizontal, 10).padding(.vertical, 5)
          }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
        Spacer()
      }
      .padding(.horizontal, 20)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
    .overlay(alignment: .bottomTrailing) {
      Text("stand-in for System Settings").font(.system(size: 9)).foregroundStyle(.tertiary).padding(6)
    }
  }
}
