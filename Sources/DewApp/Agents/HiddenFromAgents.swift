import AppKit
import DewCore
import SwiftUI

/// Dew's agents pages (`dew://agents`, `dew://agents/live`) and the coding agents' threads in the Agents hub
/// (`dew://agent-thread/…`: their transcripts, permission cards and Stop) are the person's:
/// they show coding agents' threads and answer agents' questions, so what comes in through `dew` doesn't see or drive
/// them. A window screenshot has a
/// plain placeholder where they are. `dew ui` clicks, scrolls, typing and keys aimed at them are refused, and so are
/// typing and keys while an agent's permission card has the keyboard (Return would answer it), the page commands
/// (`text`, `html`, `js`, `screenshot --page`…) and opening the pages. A `dew` from an agent and one from the person at
/// a terminal look the same, so this holds for every `dew` call; the person sees and uses them in Dew as ever.
///
/// Where they are on screen comes from a probe view behind each (`hiddenFromAgents()`), read when a command asks.
@MainActor
enum HiddenFromAgents {
  static let placeholder = "Hidden from agents"

  /// Exit status of a refusal: the same as the other things only the person does (`DewPermissionPrompts`).
  static var code: Int32 { DewPermissionPrompts.personOnlyCode }

  /// Why a `dew` command can't do `what` here.
  static func refusal(_ what: String) -> String {
    "\(what): Dew's agents pages (dew://agents) and the agents' chats in Agents are hidden from agents. Only the person sees and uses them, in Dew"
  }

  /// A page whose content is hidden: every native `dew://` page (the agents pages for now), and an agent's thread's chat
  /// in the hub (`dew://agent-thread/<id>`).
  nonisolated static func hides(_ url: URL?) -> Bool { NativePages.isNative(url) || DewPage.agentThreadID(url) != nil }

  private final class Weak { weak var view: NSView?; init(_ view: NSView) { self.view = view } }
  private static var probes: [Weak] = []

  fileprivate static func register(_ view: NSView) {
    probes = probes.filter { $0.view != nil && $0.view !== view } + [Weak(view)]
  }

  fileprivate static func unregister(_ view: NSView) {
    probes = probes.filter { $0.view != nil && $0.view !== view }
  }

  /// The permission cards that have the keyboard (Return allows): a view of each, for its window.
  private static var cardsWithKeys: [String: Weak] = [:]

  /// `view`: one in the card (nil: it doesn't have the keys, or is gone).
  static func setCardHasKeys(_ card: String, _ view: NSView?) {
    cardsWithKeys[card] = view.map(Weak.init)
    cardsWithKeys = cardsWithKeys.filter { $0.value.view != nil }
  }

  /// Whether an agent's permission card in `window` takes Return and Esc now.
  static func cardHasKeys(in window: NSWindow) -> Bool {
    cardsWithKeys.values.contains { $0.view?.window === window }
  }

  /// Where hidden pages are in `window`, in its coordinates (bottom-left), cut to the window's content.
  static func frames(in window: NSWindow) -> [NSRect] {
    let content = window.contentView.map { $0.convert($0.bounds, to: nil) } ?? NSRect(origin: .zero, size: window.frame.size)
    return probes.compactMap { entry in
      guard let view = entry.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return nil }
      let rect = view.convert(view.bounds, to: nil).intersection(content)
      return rect.isNull || rect.width < 1 || rect.height < 1 ? nil : rect
    }
  }

  /// Whether a window point (bottom-left) is over a hidden page.
  static func covers(_ point: NSPoint, in window: NSWindow) -> Bool {
    frames(in: window).contains { $0.contains(point) }
  }

  /// Whether a view (a focused field, say) sits in a hidden page.
  static func covers(_ view: NSView) -> Bool {
    guard let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return false }
    let rect = view.convert(view.bounds, to: nil)
    return covers(NSPoint(x: rect.midX, y: rect.midY), in: window)
  }

  /// `image` (the window's picture, `scale` pixels a point) with a plain placeholder over each hidden page.
  /// `also`: frames read earlier (before the capture), blanked as well.
  static func blanking(_ image: CGImage, in window: NSWindow, also earlier: [NSRect] = []) -> CGImage {
    let rects = earlier + frames(in: window).filter { !earlier.contains($0) }
    guard !rects.isEmpty else { return image }
    let scale = CGFloat(image.width) / max(window.frame.width, 1)
    guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return image }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let fill = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.95, alpha: 1)
    let ink = dark ? NSColor(white: 0.62, alpha: 1) : NSColor(white: 0.45, alpha: 1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for rect in rects {
      // Window points (bottom-left) → pixels (bottom-left, as the context draws).
      let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
      context.setFillColor(fill.cgColor)
      context.fill(pixels)
      let text = NSAttributedString(string: placeholder, attributes: [
        .font: NSFont.systemFont(ofSize: 15 * scale, weight: .medium), .foregroundColor: ink,
      ])
      let size = text.size()
      text.draw(at: NSPoint(x: pixels.midX - size.width / 2, y: pixels.midY - size.height / 2))
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage() ?? image
  }
}

private final class HiddenFromAgentsProbe: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { HiddenFromAgents.register(self) } else { HiddenFromAgents.unregister(self) }
  }
}

private struct HiddenFromAgentsMark: NSViewRepresentable {
  func makeNSView(context: Context) -> HiddenFromAgentsProbe { HiddenFromAgentsProbe() }
  func updateNSView(_ view: HiddenFromAgentsProbe, context: Context) {}
}

extension View {
  /// Marks this view as one `dew` can't see or drive (`HiddenFromAgents`).
  func hiddenFromAgents() -> some View {
    background(HiddenFromAgentsMark().allowsHitTesting(false))
  }
}
