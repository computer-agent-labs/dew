import Foundation

/// What `@3` means. The page script keeps each document's refs (`DewRefRegistry`). Every number is handed out once in
/// the app: a document numbers on from the highest any page has given, so one that comes back from the back-forward
/// cache doesn't reuse a number another document had, and a ref used on the wrong page names nothing there. So a ref
/// from another document is refused as stale instead of acting on whatever has that number now.
///
/// Numbers are given in fenced ranges (`reserve`): a call that gives refs may give numbers from its `start` up to, not
/// including, its `ceiling`, and the next call starts at that ceiling until the first one's answer says where it
/// stopped. So a call whose answer is late, lost or cancelled can't give a number a later call gives too. With a saved
/// mark (`saved`), no range goes past it: the mark is saved higher, in big blocks, before a range would, so a number
/// given before a restart is never given again after it.
public struct DewRefBook: Equatable, Sendable {
  /// The next number a call may start from: every number below it may have been given.
  public private(set) var nextStart = 1
  /// The saved high-water mark: no range goes past it until it's saved higher. Nil: nothing is saved (unit tests).
  public private(set) var saved: Int?
  /// How many ranges were reserved: an answer gives back what its range didn't use only when none was reserved after it.
  public private(set) var reservations = 0

  /// One call's range of numbers.
  public struct Reservation: Equatable, Sendable {
    public let start: Int
    /// Exclusive: the page script gives no number at or past it.
    public let ceiling: Int
    let number: Int
  }

  /// The most one call may give.
  public static let callRange = 100_000
  /// How far the saved mark moves when it does, and the room left that makes it move.
  public static let block = 1_000_000
  public static let headroom = 100_000
  /// The highest mark kept: a page's numbers are exact up to 2^53, far past any count.
  public static let highest = 1 << 52

  /// `saved`: the mark saved by an earlier launch (or nil when there's none yet) for a book that saves one; `saving`
  /// false for a book that doesn't.
  public init(saving: Bool = false, saved: Int? = nil) {
    guard saving else { return }
    self.saved = saved ?? 0
    nextStart = max(1, saved ?? 1)
  }

  /// A number some page has handed out (the page script's own count): numbers go on from past it.
  public mutating func saw(next: Int) { nextStart = max(nextStart, next) }

  public func issued(_ ref: Int) -> Bool { ref < nextStart }

  /// The mark to save before the next range can be given: nil while the saved one has room (most calls).
  public var markToSave: Int? {
    guard let saved, saved - (nextStart + Self.callRange) < Self.headroom else { return nil }
    return max(saved, nextStart) + Self.block
  }

  /// `markToSave`, once it's saved.
  public mutating func didSave(_ mark: Int) {
    guard saved != nil else { return }
    saved = max(saved ?? 0, mark)
  }

  /// The next range, or nil when the saved mark must be saved higher first (`markToSave`).
  public mutating func reserve() -> Reservation? {
    let ceiling = nextStart + Self.callRange
    if let saved, ceiling > saved { return nil }
    reservations += 1
    let reservation = Reservation(start: nextStart, ceiling: ceiling, number: reservations)
    nextStart = ceiling
    return reservation
  }

  /// The page answered `reservation`'s call: it stopped at `next`. What it didn't use is given again only when no range
  /// was reserved after it (and nothing past it was seen meanwhile). No answer (failed, cancelled, timed out): its range
  /// stays used.
  public mutating func answered(_ reservation: Reservation, next: Int?) {
    guard let next else { return }
    if reservations == reservation.number, nextStart == reservation.ceiling, next <= reservation.ceiling {
      nextStart = max(reservation.start, next)
    } else {
      saw(next: next)
    }
  }
}

/// Gives refs through page calls (`snapshot`, `elements`, a pick), one range each (`DewRefBook.reserve`). Calls run one
/// at a time when they can: the next waits for the one before (so it can start where that one stopped), but at most
/// `waitLimit`; past that it starts past the other's range, which that one can't give beyond. With a store, the saved
/// mark is written before any range would pass it, and a store that can't be written gives no refs.
@MainActor public final class DewRefAllocator {
  /// Where the saved mark lives. `load`: nil when there's none yet; throws when there is one it can't read.
  public struct Store: Sendable {
    public var load: @Sendable () throws -> Int?
    public var save: @Sendable (Int) throws -> Void
    public init(load: @escaping @Sendable () throws -> Int?, save: @escaping @Sendable (Int) throws -> Void) { self.load = load; self.save = save }
  }

  /// No refs: the mark couldn't be saved, or the one saved couldn't be read (a count started again would give numbers
  /// an earlier launch gave).
  public struct SaveFailed: Error, CustomStringConvertible {
    public var unreadable = false
    public var description: String {
      unreadable ? "Dew couldn't read its saved ref count, so it gives no refs (the file dew-ref-mark in its data folder)"
        : "Dew couldn't save its ref count, so it gave no refs (try again)"
    }
  }

  public private(set) var book = DewRefBook()
  private var store: Store?
  /// The store's mark was there but couldn't be read: no refs until it can be.
  private var unreadable = false
  /// How long a call waits for the one before it.
  public var waitLimit: TimeInterval = 3
  /// Waits for a call in flight for at most `seconds`: true when it ended. Tests pass a clock of their own.
  private let waitFor: @MainActor (Task<Void, Never>, TimeInterval) async -> Bool
  /// The call giving refs now, which the next waits for.
  private var busy: Task<Void, Never>?

  public init(waitFor: (@MainActor (Task<Void, Never>, TimeInterval) async -> Bool)? = nil) {
    self.waitFor = waitFor ?? Self.wait
  }

  /// Saves the mark with `store` from now on, going on from the mark it has (a number given before is never given again).
  public func use(_ store: Store) {
    self.store = store
    let loaded: Int?
    do {
      loaded = try store.load()
      unreadable = false
    } catch {
      loaded = nil
      unreadable = true
    }
    var book = DewRefBook(saving: true, saved: loaded)
    book.saw(next: self.book.nextStart)
    self.book = book
  }

  public func saw(next: Int) { book.saw(next: next) }

  /// Runs `call` with its range: numbers from `start`, none at or past `ceiling`. Its answer's `next` (a dictionary's)
  /// is where it stopped.
  public func giving(_ call: @escaping @MainActor (_ start: Int, _ ceiling: Int) async throws -> Any?) async throws -> Any? {
    while let running = busy {
      // Late: it can't give past its range, and the next range starts there.
      guard await waitFor(running, waitLimit) else { break }
      if busy == running { busy = nil }
    }
    // Given up on while it waited: no range for an answer no one reads.
    try Task.checkCancellation()
    if unreadable { throw SaveFailed(unreadable: true) }
    if let mark = book.markToSave {
      guard let store else { throw SaveFailed() }
      do { try store.save(mark) } catch { throw SaveFailed() }
      book.didSave(mark)
    }
    guard let reservation = book.reserve() else { throw SaveFailed() }
    let box = Box()
    let work = Task { @MainActor [self] in
      do {
        box.value = try await call(reservation.start, reservation.ceiling)
        book.answered(reservation, next: Self.next(of: box.value))
      } catch {
        box.error = error
      }
    }
    busy = work
    defer { if busy == work { busy = nil } }
    await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    if let error = box.error { throw error }
    return box.value
  }

  /// Where a page call says it stopped.
  public static func next(of answer: Any?) -> Int? { ((answer as? [String: Any])?["next"] as? NSNumber)?.intValue }

  @MainActor private final class Box {
    var value: Any?
    var error: Error?
  }

  @MainActor private final class Once {
    var continuation: CheckedContinuation<Bool, Never>?
    func finish(_ value: Bool) {
      continuation?.resume(returning: value)
      continuation = nil
    }
  }

  /// The real clock: the task's end, or `seconds`.
  static func wait(_ task: Task<Void, Never>, _ seconds: TimeInterval) async -> Bool {
    let once = Once()
    return await withCheckedContinuation { continuation in
      once.continuation = continuation
      Task { @MainActor in await task.value; once.finish(true) }
      Task { @MainActor in try? await Task.sleep(for: .seconds(seconds)); once.finish(false) }
    }
  }

  /// The mark kept in a file, written whole (to a file beside it, flushed to disk, then moved over it).
  public static func fileStore(_ url: URL) -> Store {
    Store(load: {
      guard FileManager.default.fileExists(atPath: url.path) else { return nil }
      let text = try String(contentsOf: url, encoding: .utf8)
      // A mark Dew writes is at least one block, and stays well inside what a page's numbers hold (2^53).
      guard let mark = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (1...DewRefBook.highest).contains(mark) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return mark
    }, save: { mark in
      let temporary = url.appendingPathExtension("saving")
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      FileManager.default.createFile(atPath: temporary.path, contents: nil)
      let handle = try FileHandle(forWritingTo: temporary)
      do {
        try handle.write(contentsOf: Data("\(mark)\n".utf8))
        try handle.synchronize()
        try handle.close()
      } catch {
        try? handle.close()
        throw error
      }
      guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    })
  }
}

/// The page side of refs, run in Dew's world: each document's registry (`self.__dew`), made on first use. Numbers go on
/// from `start` (`DewRefBook`): checked on every use, not just the first, because a document back from the back-forward
/// cache still has its own registry and would otherwise give out numbers another document had meanwhile. None at or past
/// `ceiling`: past it, a node gets no ref (another call may own those numbers). Each node keeps its number for as long as
/// the document lives; `spans` are the numbers this document gave, so a ref can be told apart from another's.
public enum DewRefRegistry {
  /// `dewDocId()`: the document's id in Dew's world, made on first use, and when it comes back from the back-forward
  /// cache (`self.__dewShownAt`, the page's clock), for `DewDocumentChange`.
  public static let documentStamp = #"""
    const dewDocId = () => {
      if (!self.__dewDocId) {
        self.__dewDocId = Date.now().toString(36) + Math.random().toString(36).slice(2, 10);
        if (typeof addEventListener === 'function') addEventListener('pageshow', e => { if (e.persisted) self.__dewShownAt = Date.now(); });
      }
      return self.__dewDocId;
    };
    """#

  public static func script(start: Int, ceiling: Int) -> String {
    #"""
    \#(documentStamp)
    const R = self.__dew || (self.__dew = { doc: dewDocId(), next: \#(start), spans: [], refs: new Map(), nodes: new WeakMap() });
    if (R.next < \#(start)) R.next = \#(start);
    const refOf = el => {
      let n = R.nodes.get(el);
      if (n === undefined) {
        if (R.next >= \#(ceiling)) return undefined;
        n = R.next++;
        const last = R.spans[R.spans.length - 1];
        if (last && last[1] === n) last[1] = n + 1; else R.spans.push([n, n + 1]);
        R.nodes.set(el, n);
        R.refs.set(n, new WeakRef(el));
      }
      return n;
    };
    """#
  }

  /// The document's id now, and whether it came back from the back-forward cache since `sinceMs` (the page's clock):
  /// `DewDocumentChange.Look`. Makes no registry.
  public static func lookScript(sinceMs: Double?) -> String {
    #"""
    ((since) => {
      const fresh = !self.__dewDocId;
      \#(documentStamp)
      const doc = dewDocId(), R = self.__dew;
      return { doc, fresh, refs: !!R && R.spans.length > 0, shown: since !== null && !!self.__dewShownAt && self.__dewShownAt >= since };
    })(\#(sinceMs.map { String(Int($0)) } ?? "null"))
    """#
  }

  /// The current document's refs whose nodes are still in it, as spans (`[first, last]`), at most 50 of them: what a
  /// refusal says to use instead. Needs `R`.
  public static let liveSpans = #"""
    const liveSpans = () => {
      const live = [];
      for (const [n, w] of R.refs) { const el = w.deref(); if (el && el.isConnected) live.push(n); }
      live.sort((a, b) => a - b);
      const spans = [];
      for (const n of live) {
        const last = spans[spans.length - 1];
        if (last && last[1] === n - 1) last[1] = n; else if (spans.length < 50) spans.push([n, n]); else break;
      }
      return spans;
    };
    """#
}

/// Whether a command changed a tab's top-level document, from looks before and after it (`DewRefRegistry.lookScript`):
/// told by the document's id in Dew's world, not its address.
public enum DewDocumentChange: String, Equatable, Sendable {
  /// Another document: refs from before are stale in it.
  case new = "newDocument"
  /// One back from the back-forward cache with its registry: its earlier refs work again.
  case restored = "restoredDocument"

  public struct Look: Equatable, Sendable {
    public var doc: String
    /// Its id was made by this look: nothing of Dew's had looked at it before.
    public var fresh: Bool
    /// It has a registry that gave refs.
    public var hasRefs: Bool
    /// It came back from the back-forward cache since the command began.
    public var shown: Bool

    public init(doc: String, fresh: Bool = false, hasRefs: Bool = false, shown: Bool = false) {
      self.doc = doc; self.fresh = fresh; self.hasRefs = hasRefs; self.shown = shown
    }

    public init?(json: Any?) {
      guard let json = json as? [String: Any], let doc = json["doc"] as? String else { return nil }
      self.init(doc: doc, fresh: json["fresh"] as? Bool ?? false, hasRefs: json["refs"] as? Bool ?? false, shown: json["shown"] as? Bool ?? false)
    }
  }

  /// `before`: the document's id before the command (nil when there was none: a page not loaded yet); `after`: the look
  /// after it (nil when there was none). Nil: no change, or none that can be told.
  public static func between(_ before: String?, _ after: Look?) -> DewDocumentChange? {
    guard let after, after.doc != before else { return nil }
    // No document before (a page not loaded): whatever is there now is new, whoever has looked at it since.
    guard before != nil else { return .new }
    // Back from the back-forward cache (its `pageshow` said so) with its registry: its earlier refs work again. Anything
    // else is another document, whatever made a registry in it since.
    return after.shown && after.hasRefs ? .restored : .new
  }

  /// The line a command adds. `tab`: what `--tab` takes for it.
  public func line(tab: String) -> String {
    switch self {
    case .new: "new page: refs from before are stale; run dew snapshot --tab \(tab)"
    case .restored: "restored earlier page: its earlier refs still work; run dew snapshot --tab \(tab)"
    }
  }
}

/// What a ref read as (its role, and its name) in the last output that gave it to a caller (`DewRefReadings`).
public struct DewRefReading: Equatable, Sendable {
  public var role: String
  public var name: String

  public init(role: String, name: String) { self.role = role; self.name = name }

  /// The same to someone reading it: the role, and the name but for white space. Digits count ("Cart (3)" isn't
  /// "Cart (4)"), as does case.
  public func reads(like other: DewRefReading) -> Bool {
    Self.squeezed(role) == Self.squeezed(other.role) && Self.squeezed(name) == Self.squeezed(other.name)
  }

  static func squeezed(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

  /// `link "Remove"`, or just `"Remove"` when the role is what it was.
  func said(roleToo: Bool) -> String { roleToo ? "\(role) \(DewSnapshot.quote(name))" : DewSnapshot.quote(name) }
}

/// What each ref read as when it was given to a caller, per caller, tab and document: a node a page reuses for something
/// else (a recycled row, a counter) is refused rather than acted on as what it is now. A ref with no reading isn't checked.
public struct DewRefReadings: Sendable {
  private var books: [String: [Int: DewRefReading]] = [:]
  /// Least recently given first.
  private var order: [String] = []
  /// Documents kept, and refs per document.
  public static let documents = 64
  public static let refsPerDocument = 20_000

  public init() {}

  /// `key`: the caller, the tab and the document (`DewCommands.readingsKey`).
  public mutating func delivered(_ readings: [Int: DewRefReading], key: String) {
    guard !readings.isEmpty else { return }
    var book = books[key] ?? [:]
    book.merge(readings) { _, new in new }
    if book.count > Self.refsPerDocument {
      // The lowest numbers go: the oldest given.
      for ref in book.keys.sorted().prefix(book.count - Self.refsPerDocument) { book[ref] = nil }
    }
    books[key] = book
    order.removeAll { $0 == key }
    order.append(key)
    while order.count > Self.documents { books[order.removeFirst()] = nil }
  }

  public func reading(_ ref: Int, key: String) -> DewRefReading? { books[key]?[ref] }

  /// Which refs an answer gave: all of them when it went whole (`window` nil); when a cut (`--max-chars`, `--offset`, a
  /// batch's cap) sent only the characters in `window`, those whose own row (`rows`: where it is in the whole answer, in
  /// characters) is all inside it. A ref with no row isn't given by a cut answer.
  public static func given(_ refs: Set<Int>, rows: [Int: Range<Int>], window: Range<Int>?) -> Set<Int> {
    guard let window else { return refs }
    return refs.filter { ref in rows[ref].map { !$0.isEmpty && window.contains($0.lowerBound) && $0.upperBound <= window.upperBound } ?? false }
  }

  /// Where each line is in `lines.joined(separator: "\n")` after `start` characters, counted once each: a newline is
  /// one more character, except after a line ending in "\r", which it joins into one.
  public static func lineRanges(_ lines: [String], from start: Int = 0) -> [Range<Int>] {
    var at = start
    return lines.enumerated().map { index, line in
      if index > 0, lines[index - 1].unicodeScalars.last != "\r" { at += 1 }
      let range = at..<(at + line.count)
      at = range.upperBound
      return range
    }
  }

  /// Where each of `records` (a ref and its record as the answer writes it) is in `answer`, in characters, found in order.
  public static func rows(of records: [(ref: Int, text: String)], in answer: String) -> [Int: Range<Int>] {
    var rows: [Int: Range<Int>] = [:]
    for (record, range) in zip(records, places(of: records.map(\.text), in: answer)) { if let range { rows[record.ref] = range } }
    return rows
  }

  /// Where each of `texts` is in `answer`, in characters, each found after the one before (nil: not found).
  public static func places(of texts: [String], in answer: String) -> [Range<Int>?] {
    var from = answer.startIndex
    return texts.map { text in
      guard !text.isEmpty, let found = answer.range(of: text, range: from..<answer.endIndex) else { return nil }
      let start = answer.distance(from: answer.startIndex, to: found.lowerBound)
      from = found.upperBound
      return start..<(start + text.count)
    }
  }

  /// Drops what `gone` says to (a closed page's).
  public mutating func forget(where gone: (String) -> Bool) {
    for key in order where gone(key) { books[key] = nil }
    order.removeAll { books[$0] == nil }
  }

  /// Nil: as given (or nothing to compare with). Else the refusal. `nothing`: what didn't happen ("nothing was pressed").
  public func check(_ ref: Int, key: String, now: DewRefReading, tab: String, nothing: String) -> String? {
    guard let was = reading(ref, key: key), !was.reads(like: now) else { return nil }
    let roleChanged = DewRefReading.squeezed(was.role) != DewRefReading.squeezed(now.role)
    return "@\(ref) now reads \(now.said(roleToo: roleChanged)) (was \(was.said(roleToo: roleChanged))): \(nothing) (run dew snapshot --tab \(tab))"
  }
}
