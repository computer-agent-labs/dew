import AppKit
import DewCore

// The point's card in the twin until it's drawn in AppKit: the panel (UIPointPlayer.swift) shows an empty view.

extension UIPointCardPanel {
  static func makeContent(_ model: UIPointCardModel, palette: Palette) -> NSView { NSView() }
}
