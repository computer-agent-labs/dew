#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// The twin's side of the pixel-symbols suite (Sources/DewApp/Testing/Suites/PixelSymbolsSuite.swift): `TwinSymbols`,
/// as today's PixelSymbols+SwiftUI.swift is SwiftUI's `Image(systemName:)`.
extension PixelSymbols {
  static var note: String { "twin: TwinSymbols, \(TwinSymbolOutlines.routeNote)" }

  /// This launch's route for the sidebar's symbols (an A/A pass drew them as SwiftUI's outline in one launch and as
  /// AppKit's bitmap in the next): for each, AppKit's image size, `TwinSymbols`' size and whether it has an outline, and
  /// whether the table placed it.
  static func routeProbe(scale: CGFloat) -> String {
    let probes: [(String, CGFloat, NSFont.Weight)] = [("star", 18, .medium), ("plus", 18, .medium), ("star", 14, .regular),
                                                      ("house.fill", 14, .regular), ("rectangle.righthalf.inset.filled", 12, .semibold)]
    return probes.map { name, size, weight in
      let appKit = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight, scale: .medium))
      let twin = TwinSymbols.image(name, pointSize: size, weight: weight, color: .labelColor, appearance: NSAppearance(named: .aqua)!,
                                   scale: scale)
      let placed = appKit.flatMap { TwinSymbolOutlines.placed(name, pointSize: size, weight: weight, symbol: $0, scale: scale) }
      return "\(name) \(Int(size))\(weight == .regular ? "" : " \(weight.rawValue)"): appKit \(appKit.map { "\($0.size)" } ?? "none")"
        + " twin \(twin.map { "\($0.size) outline \($0.outline != nil)" } ?? "none") placed \(placed.map { "\($0.size.map { "\($0)" } ?? "-") shape \($0.isShape)" } ?? "nil")"
    }.joined(separator: "; ")
  }

  /// The 64 cells, each a layer `TwinSymbols` shows its symbol in, at its cell's top left. The symbols go on once the
  /// grid is in its window, as the twin's controls apply them to layers already in place: applied to a layer outside a
  /// flipped tree, the outline is fitted for an unflipped one and comes out upside down.
  static func grid(dark: Bool, scale: CGFloat) -> NSView {
    let view = Grid(frame: CGRect(x: 0, y: 0, width: cell * 8, height: cell * 8))
    view.wantsLayer = true
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    for (si, s) in symbols.enumerated() {
      for (ci, ink) in inks.enumerated() {
        guard let rendered = TwinSymbols.image(s.name, pointSize: s.size, weight: s.weight, color: ink.color, appearance: appearance, scale: scale)
        else { continue }
        let layer = CALayer()
        layer.frame = CGRect(origin: origin(si * inks.count + ci), size: rendered.size)
        view.cells.append((layer, rendered))
      }
    }
    return view
  }

  private final class Grid: NSView {
    var cells: [(CALayer, TwinSymbols.Rendered)] = []
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil, let root = layer else { return }
      for (cell, rendered) in cells where cell.superlayer == nil {
        root.addSublayer(cell)
        rendered.apply(to: cell)
      }
    }
  }

  /// `items` as `TwinSymbols` makes them: the frame it lays out (its `size`) and the outline's box in it (kind S), or
  /// the bitmap (kind I).
  static func measure(_ items: [Item], cell: CGFloat, columns: Int, window: NSWindow, ctx: E2EContext) async -> [String] {
    let appearance = NSAppearance(named: .aqua)!
    let scale = window.backingScaleFactor
    return items.map { item in
      guard let r = TwinSymbols.image(item.name, pointSize: item.size, weight: item.weight, color: .black, appearance: appearance, scale: scale) else {
        return line(item, frame: .zero, kind: "-", box: nil)
      }
      if let outline = r.outline {
        return line(item, frame: r.size, kind: "S", box: outline.boundingBoxOfPath, path: wantsPath(item) ? outline : nil)
      }
      return line(item, frame: r.size, kind: "I", box: CGRect(origin: .zero, size: r.size))
    }
  }
}
