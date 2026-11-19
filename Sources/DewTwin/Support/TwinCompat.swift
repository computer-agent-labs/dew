import Foundation

/// Bugs of today's app the twin copies on purpose, each behind one named switch (the twin pixel-identical to today's,
/// bug included). On by default: the twin looks as today's does. Off: the twin does what today's meant to do. When
/// today's bug is fixed, its switch goes (the twin's own code is then the off path).
///
/// The list (also each switch's doc):
/// - `copyTodayTranslatorPopoverHeight`: the translator popover's height.
@MainActor
enum TwinCompat {
  /// Today's translator popover (`DewAgentPopoverAnchor`, `sizingOptions = .preferredContentSize`) takes its size before its
  /// language list has measured itself (`ModalOptionList`'s `contentHeight` is 0 then) and never grows: 350 × 125 for
  /// content 185 tall, the content centred in it, so the window cuts off the top of the "Translate to" row and the
  /// "Don't show for …" row. On: the twin's popover is that size, its
  /// content centred and cut the same way (`TwinTodayTranslatorHost`). Off: it grows to its content.
  /// `DEW_TWIN_COMPAT_TRANSLATOR_GROWS=1` turns it off for a run (the pixel suites capture both).
  static var copyTodayTranslatorPopoverHeight = ProcessInfo.processInfo.environment["DEW_TWIN_COMPAT_TRANSLATOR_GROWS"] != "1"
}
