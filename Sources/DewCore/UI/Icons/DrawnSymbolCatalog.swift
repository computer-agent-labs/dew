import CoreGraphics
import Foundation

/// The drawn symbols this app can draw now (`DrawnSymbol`), by id: the library's, as it changes (`BrowserLibrary.
/// drawnSymbols`), and Dew Agent's drafts while a chat shows them (`addDraft`). Each symbol's outline is made once per weight,
/// off the main thread (stroking a drawing within every limit can still take a few tenths of a second, and a synced one
/// is anyone's), and kept until its source changes. Posts `didChange` after any change and when an outline is made, so
/// what draws a drawn icon draws it again (a command's icon can arrive before its symbol: the two are synced apart).
@MainActor
public enum DrawnSymbolCatalog {
  public static let didChange = Notification.Name("DrawnSymbolCatalog.didChange")

  private static var saved: [UUID: DrawnSymbol] = [:]
  private static var drafts: [UUID: DrawnSymbol] = [:]
  private struct Key: Hashable { var id: UUID; var svg: String; var weight: CGFloat }
  private static var outlines: [Key: CGPath?] = [:]
  private static var making: [Key: Task<Outline, Never>] = [:]

  /// A symbol by id: the library's, else a draft.
  public static func symbol(_ id: UUID) -> DrawnSymbol? { saved[id] ?? drafts[id] }

  /// Whether `id` is a draft, not kept in the library.
  public static func isDraft(_ id: UUID) -> Bool { saved[id] == nil && drafts[id] != nil }

  /// Where a symbol's outline at a weight is.
  public enum State {
    /// Made: draw it.
    case ready(CGPath)
    /// Being made off the main thread: hold its place (`didChange` follows), don't draw another icon in it.
    case pending
    /// Not here (not synced yet), in a newer format, or failing the checks: the caller draws its own icon.
    case missing
  }

  /// The outline of `id` at `weight` (`NSFont.Weight.rawValue`): y down, the 120-unit canvas. Starts making it when it
  /// isn't made yet.
  public static func state(_ id: UUID, weight: CGFloat) -> State {
    guard let key = key(id, weight: weight) else { return .missing }
    if let known = outlines[key] { return known.map(State.ready) ?? .missing }
    _ = start(key)
    return .pending
  }

  /// The outline, once it's made; nil while it's made and when it's missing (`state` tells them apart).
  public static func outline(_ id: UUID, weight: CGFloat) -> CGPath? {
    if case .ready(let path) = state(id, weight: weight) { return path }
    return nil
  }

  /// The outline, waiting for it to be made (the draw tool, tests).
  public static func outlineMade(_ id: UUID, weight: CGFloat) async -> CGPath? {
    guard let key = key(id, weight: weight) else { return nil }
    if let known = outlines[key] { return known }
    return await start(key).value.path
  }

  /// An outline made elsewhere from the same source (`BrowserLibrary.keepDrawnSymbol` has just checked it at regular).
  public static func seed(_ symbol: DrawnSymbol, weight: CGFloat, outline: CGPath) {
    outlines[Key(id: symbol.id, svg: symbol.svg, weight: weight)] = outline
  }

  private static func key(_ id: UUID, weight: CGFloat) -> Key? {
    guard let symbol = symbol(id), symbol.format == DrawnSymbol.currentFormat else { return nil }
    return Key(id: id, svg: symbol.svg, weight: weight)
  }

  private static func start(_ key: Key) -> Task<Outline, Never> {
    if let running = making[key] { return running }
    let svg = key.svg, weight = key.weight
    let task = Task<Outline, Never> {
      let made = await Task.detached(priority: .userInitiated) { () -> Outline in Outline(path: try? DrawnSymbolOutline.make(svg, weight: weight)) }.value
      making[key] = nil
      // Still its source: kept, and what draws it draws again.
      if symbol(key.id)?.svg == key.svg {
        outlines[key] = made.path
        NotificationCenter.default.post(name: didChange, object: nil)
      }
      return made
    }
    making[key] = task
    return task
  }

  /// Every outline being made, finished (tests).
  static func settle() async {
    while let task = making.values.first { _ = await task.value }
  }

  /// Whether an outline is kept for that exact source (tests).
  static func hasOutline(_ id: UUID, svg: String, weight: CGFloat) -> Bool { outlines[Key(id: id, svg: svg, weight: weight)] != nil }

  /// A path handed back from the background (CGPath is immutable once made, but not marked Sendable).
  struct Outline: @unchecked Sendable { var path: CGPath? }

  /// The library's symbols, as they are now (replacing the ones before).
  public static func take(_ symbols: [DrawnSymbol]) {
    let next = Dictionary(symbols.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    guard next != saved else { return }
    saved = next
    forgetUnused()
    // Regular's outlines start now, as the library loads or syncs, so most are made before the first frame draws them.
    for id in next.keys { if let key = key(id, weight: 0), outlines[key] == nil { _ = start(key) } }
    NotificationCenter.default.post(name: didChange, object: nil)
  }

  /// A draft Dew Agent drew, shown before the person keeps it (never synced or saved).
  public static func addDraft(_ symbol: DrawnSymbol) {
    drafts[symbol.id] = symbol
    NotificationCenter.default.post(name: didChange, object: nil)
  }

  public static func removeDrafts(_ ids: some Sequence<UUID>) {
    var changed = false
    for id in ids where drafts.removeValue(forKey: id) != nil { changed = true }
    guard changed else { return }
    forgetUnused()
    NotificationCenter.default.post(name: didChange, object: nil)
  }

  /// Outlines of sources no symbol has any more.
  private static func forgetUnused() {
    outlines = outlines.filter { key, _ in symbol(key.id)?.svg == key.svg }
  }

  /// Back to empty (tests).
  public static func reset() {
    saved = [:]
    drafts = [:]
    outlines = [:]
    making = [:]
  }
}
