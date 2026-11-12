import AppKit
import DewCore
import SwiftUI

/// The notes that lift from the player card's icon while its page plays music (Arc's own, from a help page clip).
///
/// Three notes (♫ ♪ ♪), one after the other every 0.9 s: each comes out small at the icon's top edge, rises some 20 pt
/// slowing down, drifts to a side and leans as it goes, grows, and fades away, the way smoke leaves. In the sidebar's
/// ink, flat. While `rising`; when it ends the notes in the air fade where they are.
///
/// Core Animation: the loop runs in the render server, with no work on the main thread while the music plays.
struct NowPlayingNotes: NSViewRepresentable {
  let rising: Bool
  @Environment(\.animationPolicy) private var animationPolicy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// The view's box (`NowPlayingNotesView.size`), and the notes' start in it.
  static let size = NowPlayingNotesView.size
  static let origin = NowPlayingNotesView.origin

  func makeNSView(context: Context) -> NowPlayingNotesView { NowPlayingNotesView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NowPlayingNotesView, context: Context) -> CGSize? { Self.size }

  func updateNSView(_ view: NowPlayingNotesView, context: Context) {
    view.update(rising: rising && animationPolicy.enabled && !reduceMotion, ink: Color.primary.resolve(in: context.environment).cgColor)
  }
}
