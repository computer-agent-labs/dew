import AppKit

/// Today's `DewMenuList.hiddenWindow` (DewCore's SwiftUI list): the identifier a list window hidden from agents carries,
/// which `dew ui state` (DewCommands+UIState, shared) leaves out. The twin's own lists set the same identifier.
enum DewMenuList {
  static let hiddenWindow = NSUserInterfaceItemIdentifier("dew.menuList.hidden")
}
