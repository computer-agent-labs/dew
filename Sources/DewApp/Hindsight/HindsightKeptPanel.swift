import AppKit
import DewCore
import SwiftUI

/// "What Hindsight kept": the text Hindsight kept of a page, as it was kept, read-only, with Forget.
/// Hindsight is never a black box: what it would give Dew Agent is what this shows.
@MainActor
enum HindsightKeptPanel {
  private static var panel: NSPanel?

  static func show(_ page: HindsightPage, forget: @escaping @MainActor () -> Void) {
    panel?.close()
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 620), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered, defer: false)
    panel.title = "What Hindsight kept"
    panel.isReleasedWhenClosed = false
    panel.contentView = NSHostingView(rootView: KeptView(page: page, forget: { [weak panel] in
      forget()
      panel?.close()
    }, close: { [weak panel] in panel?.close() }))
    panel.center()
    panel.makeKeyAndOrderFront(nil)
    Self.panel = panel
  }

  private struct KeptView: View {
    let page: HindsightPage
    let forget: () -> Void
    let close: () -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Text(page.title.isEmpty ? (page.url.host ?? page.url.absoluteString) : page.title).font(.system(size: 15, weight: .semibold))
        Text("\(page.url.host ?? page.url.absoluteString) · read \(page.capturedAt.formatted(date: .abbreviated, time: .shortened))")
          .font(.system(size: 12)).foregroundColor(.secondary)
        if page.flags > 0 {
          Text("\(page.flags) \(page.flags == 1 ? "passage reads" : "passages read") like instructions to an AI. They're the page's words, not yours.")
            .font(.system(size: 12)).foregroundColor(.orange)
        }
        ScrollView {
          Text(page.text).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        HStack {
          Text(AppExtras.hindsight?.keptNote ?? "Kept on this Mac.").font(.system(size: 12)).foregroundColor(.secondary)
          Spacer()
          Button("Forget this page", role: .destructive, action: forget)
          Button("Close", action: close).keyboardShortcut(.defaultAction)
        }
      }
      .padding(16)
      .frame(minWidth: 420, minHeight: 360)
    }
  }
}
