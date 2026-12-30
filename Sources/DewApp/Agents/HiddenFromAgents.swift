import AppKit
import DewCore

/// Dew's agents pages (`dew://agents…`) and the coding agents' threads in the Agents hub
/// (`dew://agent-thread/…`: their transcripts, permission cards and Stop) are the person's:
/// they show coding agents' threads and answer agents' questions, so what comes in through `dew` doesn't see or drive
/// them. So is the recovery code page (`dew://recovery-code`): the code is a
/// credential, and its window isn't screenshotted at all while it shows (`DewCommands.showsRecoveryCode`). A window
/// screenshot has a plain placeholder where they are. `dew ui` clicks, scrolls, typing and keys aimed at them are refused, and so are
/// the page commands (`text`, `html`, `js`, `screenshot --page`…) and opening the pages. (An agent's permission card
/// takes no Return: its Allow is a click only.) A `dew` from an agent and one from the person at
/// a terminal look the same, so this holds for every `dew` call; the person sees and uses them in Dew as ever.
///
/// Where they are on screen comes from a probe view behind each (`HiddenFromAgentsProbe`), read when a command asks.
@MainActor
enum HiddenFromAgents {
  static let placeholder = "Hidden from agents"

  /// Exit status of a refusal: the same as the other things only the person does (`DewPermissionPrompts`).
  static var code: Int32 { DewPermissionPrompts.personOnlyCode }

  /// Why a `dew` command can't do `what` here.
  static func refusal(_ what: String) -> String {
    "\(what): Dew's agents pages (dew://agents), the agents' chats in Ask Dew and the recovery code page are hidden from agents. Only the person sees and uses them, in Dew"
  }

  /// A page whose content is hidden: every native `dew://` page (the agents pages for now), an agent's thread's chat
  /// in the hub (`dew://agent-thread/<id>`), and the recovery code page (`dew://recovery-code`: the code is a credential).
  nonisolated static func hides(_ url: URL?) -> Bool {
    NativePages.isNative(url) || DewPage.agentThreadID(url) != nil || DewPage.page(url) == .recoveryCode
  }

  /// A page hidden by its address (`hides(_:)`), or one Dew opened for itself for a moment (`TabLiveState.isDewsOwn`: a
  /// sign-in or approval page, which can hold a code or an account's sign-in).
  static func hides(_ tab: BrowserTab) -> Bool { hides(tab.url) || tab.liveState.isDewsOwn }

  /// Why a `dew` command can't do `what` on `tab`.
  static func refusal(_ what: String, tab: BrowserTab) -> String {
    tab.liveState.isDewsOwn && !hides(tab.url)
      ? "\(what): it's a page Dew opened for itself for a moment (a sign-in or an approval), and hidden from agents. Only the person sees and uses it, in Dew"
      : refusal(what)
  }

  private final class Weak { weak var view: NSView?; init(_ view: NSView) { self.view = view } }
  private static var probes: [Weak] = []

  static func register(_ view: NSView) {
    probes = probes.filter { $0.view != nil && $0.view !== view } + [Weak(view)]
  }

  static func unregister(_ view: NSView) {
    probes = probes.filter { $0.view != nil && $0.view !== view }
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
  /// `also`: frames read earlier (before the capture), blanked as well. Nil when it couldn't be drawn, or the window isn't
  /// the size it had when the picture was `taken`: the places wouldn't match it.
  static func blanking(_ image: CGImage, in window: NSWindow, taken size: NSSize, also earlier: [NSRect] = []) -> CGImage? {
    let rects = earlier + frames(in: window).filter { !earlier.contains($0) }
    guard !rects.isEmpty else { return image }
    guard window.frame.size == size else { return nil }
    let scale = CGFloat(image.width) / max(window.frame.width, 1)
    guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let appearance = window.effectiveAppearance
    // color: no theme here: the screenshot placeholder has no themed view owner
    let fill = NSColor.background2.cgColor(in: appearance)
    let ink = NSColor(cgColor: NSColor.textTertiary.cgColor(in: appearance)) ?? .textTertiary
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for rect in rects {
      // Window points (bottom-left) → pixels (bottom-left, as the context draws).
      let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
      context.setFillColor(fill)
      context.fill(pixels)
      let text = NSAttributedString(string: placeholder, attributes: [
        // Inside its place: a suggested password's is one line of a row.
        // text-size: drawn into the picture an agent gets, never shown to the person
        .font: NSFont.systemFont(ofSize: min(15, rect.height * 0.6, rect.width / 10) * scale, weight: .medium), .foregroundColor: ink,
      ])
      let size = text.size()
      text.draw(at: NSPoint(x: pixels.midX - size.width / 2, y: pixels.midY - size.height / 2))
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()
  }
}

/// The probe behind a hidden page: where it is on screen (registered while it's in a window).
final class HiddenFromAgentsProbe: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { HiddenFromAgents.register(self) } else { HiddenFromAgents.unregister(self) }
  }
}
