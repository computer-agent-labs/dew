import Foundation

/// Bugs of today's app the twin copies on purpose, each behind one named switch (the twin pixel-identical to today's,
/// bug included). On by default: the twin looks as today's does. Off: the twin does what today's meant to do. When
/// today's bug is fixed, its switch goes (the twin's own code is then the off path).
///
/// The list (also each switch's doc):
/// - `copyTodayTranslatorPopoverHeight`: the translator popover's height (off since main cea197374 fixed today's).
@MainActor
enum TwinCompat {
  /// Today's translator popover (`DewAgentPopoverAnchor`, `sizingOptions = .preferredContentSize`) takes its size before its
  /// language list has measured itself (`ModalOptionList`'s `contentHeight` is 0 then) and never grows: 350 × 125 for
  /// content 185 tall, the content centred in it, so the window cuts off the top of the "Translate to" row and the
  /// "Don't show for …" row. On: the twin's popover is that size, its
  /// content centred and cut the same way (`TwinTodayTranslatorHost`). Off: it grows to its content.
  /// Off by default since cea197374: today's popovers take their content's new size at once, and today's
  /// translator now grows to 350 × 185 (1x, `dew-agent-rewrite/translator: a French page…`, both apps at 72707d16a), so
  /// the twin grows too. `DEW_TWIN_COMPAT_TRANSLATOR_GROWS=0` turns it back on for a run against a today's
  /// build from before cea197374. The switch goes once no pixel run compares with such a build.
  static var copyTodayTranslatorPopoverHeight = ProcessInfo.processInfo.environment["DEW_TWIN_COMPAT_TRANSLATOR_GROWS"] == "0"
}
