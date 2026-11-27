import AppKit
import DewCore
import SwiftUI

// The page area's colours for an error card's picture (`DewCommands.pageImage`), from today's SwiftUI palette:
// kept apart so the AppKit twin shares the rest and gives its own
// (DewCommands+CertificateWarnings+Twin.swift).

extension DewCommands {
  /// `ErrorPageView`'s: the palette's background, and Go back's accent (the side view's on a side page).
  static func warningColours(_ palette: Palette, side: Bool) -> AgentErrorCard.Readout.Colours {
    AgentErrorCard.Readout.Colours(background: NSColor(palette.background), accent: NSColor(side ? palette.accentAlt : palette.accent))
  }
}
