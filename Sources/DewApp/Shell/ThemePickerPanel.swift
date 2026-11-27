import AppKit
import DewCore
import SwiftUI

/// The theme picker over the window (Arc's place for it: the window's bottom-left corner, like a popover from the
/// sidebar), on the panels' glass (`PanelGlass`), so the window around it is the live preview. A click elsewhere in the
/// window or Esc puts it away; the theme is saved as it changes (`AppState.customTheme`).
struct ThemePickerPanel: View {
  @Environment(AppState.self) private var app
  let windowSize: CGSize
  /// The picker's own height, to fit it into a short window.
  @State private var pickerHeight: CGFloat = 0

  static let cornerRadius: CGFloat = 22
  /// From the window's bottom-left corner.
  static let inset: CGFloat = 14

  var body: some View {
    ZStack(alignment: .bottomLeading) {
      // Clicks outside put the picker away (the window behind stays visible: no dimming, it's the preview).
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture { close() }
        .accessibilityHidden(true)
      Group {
        // Incognito's window keeps its own dark look: a message in place of the controls (nothing here changes it).
        if app.showsIncognito {
          IncognitoThemeMessage()
        } else {
          ThemePickerView(theme: Binding(get: { app.preferences.customTheme }, set: { app.customTheme = $0 }))
        }
      }
        .background { PanelGlass(cornerRadius: Self.cornerRadius, rimInset: 0) }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pickerHeight = $0 }
        .scaleEffect(fitScale, anchor: .bottomLeading)
        // In the window's corner: its shadow fades out within the inset on the left and below, where the window ends.
        .glassPanelShadow()
        .environment(\.panelShadowRoom, ShadowFade(leading: Self.inset, bottom: Self.inset,
                                                    cornerRadius: app.layout.windowCornerRadius))
        .padding(Self.inset)
        .transition(.scale(scale: 0.94, anchor: .bottomLeading).combined(with: .opacity))
        .e2eFrame("themePicker")
    }
    .frame(width: windowSize.width, height: windowSize.height, alignment: .bottomLeading)
    // Esc is a modal's while one is up over the picker (⌘K's Lazy Search): it closes that, not the picker behind it.
    .background(EscapeMonitor {
      guard !app.isAnyModalShowing else { return false }
      close()
      return true
    })
  }

  /// Windows go down to 400 pt, shorter than the picker: it's scaled down to fit, so its top stays in the window.
  private var fitScale: CGFloat {
    guard pickerHeight > 0 else { return 1 }
    return min(1, (windowSize.height - 2 * Self.inset) / pickerHeight)
  }

  private func close() {
    withAnimation(AnimationPolicy.app(.fastSnap)) { app.showsThemePicker = false }
  }
}

/// The picker in an incognito workspace: why the theme can't change there, and where it can.
private struct IncognitoThemeMessage: View {
  var body: some View {
    VStack(spacing: 10) {
      DewImage.symbol(.incognito)
        .font(.system(size: 22))
        .foregroundStyle(.secondary)
      Text(ThemePickerView.incognitoMessageParts.joined(separator: "\n\n"))
        .font(.system(size: 13))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 22)
    .padding(.vertical, 20)
    .frame(width: ThemePickerView.width)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("themePicker.incognito")
    .e2eFrame("themePicker.incognito")
  }
}

/// Calls `action` on Esc while it's in the window (a local key monitor: the picker takes no keyboard focus, so the page
/// keeps its own); Esc goes on to the rest of the app when `action` returns false.
private struct EscapeMonitor: NSViewRepresentable {
  let action: () -> Bool

  func makeNSView(context: Context) -> MonitorView {
    let view = MonitorView()
    view.action = action
    return view
  }

  func updateNSView(_ view: MonitorView, context: Context) { view.action = action }

  final class MonitorView: NSView {
    var action: () -> Bool = { false }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        nonisolated(unsafe) let e = event
        let handled = MainActor.assumeIsolated { () -> Bool in
          guard let self, e.keyCode == 53, e.window === self.window else { return false }
          return self.action()
        }
        return handled ? nil : event
      }
    }

    override func removeFromSuperview() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      super.removeFromSuperview()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}
