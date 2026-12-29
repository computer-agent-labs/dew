import AppKit
import DewCore

extension AppExtras {
  static var newPageAsk: (any NewPageAskExtras)? { object as? any NewPageAskExtras }
}

/// Asking Dew Agent from a New Page (its search's Ask, `NewPageSearchMode.ask`). Without it (nil) the toggle has no Ask.
@MainActor
protocol NewPageAskExtras: AnyObject {
  /// Dew Agent's field for `app`'s New Pages, drawn with no box of its own: the search's card is its box.
  func newPageAskField(in app: AppState, look: NewPageAskLook) -> any NewPageAskField
}

/// How Dew Agent's field lies in the search's card, so its words are as the search's.
struct NewPageAskLook {
  /// The words' size at Default, as the search's.
  var fontSize: CGFloat
  /// The first line's row, as tall as the search's field.
  var rowHeight: CGFloat
  /// The placeholder's ink on the New Page's glass.
  var placeholderInk: NSColor
}

/// Dew Agent's field on a New Page: the words from its leading edge, one line centered in the first row, and under them a
/// row with the agent, its menus and Attach. Return sends.
@MainActor
protocol NewPageAskField: NSView {
  /// How much of its height is under the words: the row with the agent, its menus and Attach.
  func underHeight(width: CGFloat) -> CGFloat
  /// What's under the search's card while it asks: things to start on and the latest chats.
  var under: any NewPageAskUnder { get }
  /// Something is written.
  var hasWords: Bool { get }
  var onWordsChange: (() -> Void)? { get set }
  /// Its height changed (a line more or less, a picture).
  var onHeightChange: (() -> Void)? { get set }
  /// ⇥ or ⇧⇥ (`back`): true when it was taken.
  var onTab: ((_ back: Bool) -> Bool)? { get set }
  /// ⌫ with nothing written.
  var onDeleteWhenEmpty: (() -> Void)? { get set }
  var onEscape: (() -> Void)? { get set }
  /// A question went, and its thread is on screen with the keyboard.
  var onAsked: (() -> Void)? { get set }
  /// Another agent was picked on the page: `textView` is that agent's field, to take the keyboard.
  var onFieldChange: (() -> Void)? { get set }
  /// The view that takes the keyboard.
  var textView: NSTextView { get }
  func height(width: CGFloat) -> CGFloat
  /// Its words and placeholder, off as soon as the search has the field's place back: the two never show at once.
  func showWords(_ shown: Bool)
  /// Words typed or dictated before they got here go after what's written.
  func take(_ words: String, byAgent: Bool, notTyped: Bool)
}

/// What a New Page shows under its search's card while it asks, on the page's glass: things to start on and the latest chats.
@MainActor
protocol NewPageAskUnder: NSView {
  /// Its height in a place this wide, with `room` down to the page's end: 0 when nothing fits.
  func height(width: CGFloat, room: CGFloat) -> CGFloat
  /// Its height may have changed (a chat came or went, every chat asked for).
  var onHeightChange: (() -> Void)? { get set }
  /// Its cards, for the page to give their glass (`EmbossedCard.pageGlass`).
  var glassCards: [EmbossedCard] { get }
  /// Back to how it opens, for the next time it shows.
  func reset()
}
