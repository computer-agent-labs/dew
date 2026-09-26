import Foundation

/// The app's extensions system as seen by commands and modals (installed on `CommandEnvironment.extensions`). When set,
/// commands use it instead of the `CommandContext` extension hooks, so `AppState` doesn't need to implement them.
@MainActor
public protocol ExtensionCommandHandling: AnyObject {
  /// Active extensions of the current workspace, launcher order.
  var activeExtensionSummaries: [ExtensionSummary] { get }
  func toggleExtensionPopup(_ extensionID: String)
  func importUnpackedExtension()
  /// The command system's modal changed (a centered popup replaced by another modal must close).
  func modalDidChange(from oldValue: Modal?, to newValue: Modal?)
  /// The default password manager when it is an active extension (P opens its popup).
  var defaultPasswordManagerExtensionID: String? { get }
}

public extension CommandEnvironment {
  var activeExtensions: [ExtensionSummary] { extensions?.activeExtensionSummaries ?? context.activeExtensions }

  func toggleExtensionPopup(_ extensionID: String) {
    if let extensions { extensions.toggleExtensionPopup(extensionID) } else { context.toggleExtensionPopup(extensionID) }
  }

  func importUnpackedExtension() {
    if let extensions { extensions.importUnpackedExtension() } else { context.importUnpackedExtension() }
  }
}
