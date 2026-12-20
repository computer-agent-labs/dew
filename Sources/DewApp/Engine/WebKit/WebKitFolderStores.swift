import Foundation
import ObjectiveC
import WebKit

/// A persistent `WKWebsiteDataStore` made from a folder of Dew's choosing (`WebKitStoreLocation`): WebKit's private
/// `-[_WKWebsiteDataStoreConfiguration initWithDirectory:]` and `-[WKWebsiteDataStore _initWithConfiguration:]`
/// (macOS 15.2 and later). Every kind of data (cookies, local storage, IndexedDB, Cache Storage, the network cache) goes
/// in that one folder, laid out as an identifier store's. Such a store has no identifier (`identifier` is nil), and
/// WebKit's per-type folder setters raise on a configuration made with one, so the two are never mixed. Checked with
/// `class_respondsToSelector` first: a WebKit without either call makes identifier stores, as before.
enum WebKitFolderStores {
  private static let configurationClass: AnyClass? = NSClassFromString("_WKWebsiteDataStoreConfiguration")
  private static let initWithDirectory = NSSelectorFromString("initWithDirectory:")
  private static let initWithConfiguration = NSSelectorFromString("_initWithConfiguration:")
  private static let alloc = NSSelectorFromString("alloc")

  /// Whether this WebKit makes stores from a folder.
  static let available: Bool = {
    guard let configurationClass else { return false }
    return class_respondsToSelector(configurationClass, initWithDirectory)
      && class_respondsToSelector(WKWebsiteDataStore.self, initWithConfiguration)
  }()

  /// A persistent store whose data is all in `folder`, or nil when this WebKit has no folder stores.
  static func store(at folder: URL) -> WKWebsiteDataStore? {
    guard available, let configurationClass,
          let configuration = make(configurationClass, initWithDirectory, folder as NSURL),
          let store = make(WKWebsiteDataStore.self, initWithConfiguration, configuration) else { return nil }
    return store as? WKWebsiteDataStore
  }

  /// `[[cls alloc] <initializer>:argument]`. `alloc` returns its object retained, the initializer consumes it and
  /// returns its result retained: raw pointers carry both, so Swift neither releases nor retains them in between.
  private static func make(_ cls: AnyClass, _ initializer: Selector, _ argument: AnyObject) -> AnyObject? {
    typealias Alloc = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
    typealias Initialize = @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject) -> UnsafeMutableRawPointer?
    guard let metaclass = object_getClass(cls),
          let allocIMP = class_getMethodImplementation(metaclass, alloc),
          let initIMP = class_getMethodImplementation(cls, initializer),
          let allocated = unsafeBitCast(allocIMP, to: Alloc.self)(cls, alloc),
          let made = unsafeBitCast(initIMP, to: Initialize.self)(allocated, initializer, argument) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(made).takeRetainedValue()
  }
}
