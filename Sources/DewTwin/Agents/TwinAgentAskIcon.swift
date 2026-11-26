import AppKit
import DewCore

/// The icon an outside agent's ask and its thread show (Content/Modals/AgentDialogCard.swift's `AgentAskIcon`, in
/// AppKit): a known agent's own mark (`KnownAgent.logoAsset`), else the plain terminal symbol
/// (filled), in the label's quieter colour: an app or program can't borrow an agent's look by its name.
@MainActor
enum TwinAgentAskIcon {
  case image(NSImage)
  case symbol(String)

  static func icon(for agent: AgentIdentity) -> TwinAgentAskIcon {
    if let asset = KnownAgent.logoAsset(for: agent), let image = NSImage(named: asset) { return .image(image) }
    return .symbol("apple.terminal.fill")
  }

  /// The symbol's colour (nil: the accent's, for an agent's own mark it's not used).
  static func colour(for agent: AgentIdentity) -> NSColor? {
    KnownAgent.logoAsset(for: agent) == nil ? .secondaryLabelColor : nil
  }
}
