import AppKit
import DewCore

// The page area's colours for an error card's picture (`DewCommands.pageImage`), from the twin's AppKit palette
// (DewCommands+CertificateWarnings+SwiftUI.swift is today's).

extension DewCommands {
  /// `TwinErrorPage`'s: the palette's background, and Go back's accent (the side view's on a side page).
  static func warningColours(_ palette: Palette, side: Bool) -> AgentErrorCard.Readout.Colours {
    AgentErrorCard.Readout.Colours(background: palette.background, accent: side ? palette.accentAlt : palette.accent)
  }
}
