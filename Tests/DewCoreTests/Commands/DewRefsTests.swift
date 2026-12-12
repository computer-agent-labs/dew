import JavaScriptCore
import XCTest
@testable import DewCore

/// How ref numbers are given (`DewRefBook`, `DewRefAllocator`, the page side in `DewRefRegistry`), saved across
/// launches, checked against what they read as (`DewRefReadings`), and how a command tells a document changed
/// (`DewDocumentChange`). The page side runs in JavaScriptCore here, the real script; end to end in `ui/dew cli*`.
@MainActor final class DewRefsTests: XCTestCase {
  // MARK: A page

  /// A document's registry in Dew's world: the real page script, numbering plain objects for nodes.
  final class Page {
    let context = JSContext()!

    init() { context.evaluateScript("var self = this; self.__kept = [];") }

    /// Numbers `count` new nodes in a call given `start` and `ceiling`: their refs (nil past the ceiling), and where the
    /// document's count stopped.
    func number(_ count: Int, start: Int, ceiling: Int) -> (refs: [Int?], next: Int) {
      let script = """
        (() => {
          \(DewRefRegistry.script(start: start, ceiling: ceiling))
          const refs = [];
          for (let i = 0; i < \(count); i++) { const el = {}; self.__kept.push(el); const n = refOf(el); refs.push(n === undefined ? null : n); }
          return JSON.stringify({ refs, next: R.next });
        })()
        """
      let json = context.evaluateScript(script)?.toString() ?? "{}"
      let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
      return ((object["refs"] as? [Any] ?? []).map { ($0 as? NSNumber)?.intValue }, (object["next"] as? NSNumber)?.intValue ?? 0)
    }
  }

  /// The numbers a call gave (`nil`s past its ceiling left out).
  func given(_ refs: [Int?]) -> Set<Int> { Set(refs.compactMap { $0 }) }

  /// A saved mark in memory: what a later launch reads, and how many times it was written.
  final class MemoryStore: @unchecked Sendable {
    var mark: Int?
    var saves = 0
    var fails = false
    var store: DewRefAllocator.Store {
      DewRefAllocator.Store(load: { self.mark }, save: { mark in
        if self.fails { throw CocoaError(.fileWriteNoPermission) }
        self.mark = mark
        self.saves += 1
      })
    }
  }

  /// Waits for the call before as long as it takes: calls run one after another.
  static let patient: @MainActor (Task<Void, Never>, TimeInterval) async -> Bool = { task, _ in await task.value; return true }
  /// The clock has passed the wait limit: a call in flight is given up on at once.
  static let lapsed: @MainActor (Task<Void, Never>, TimeInterval) async -> Bool = { _, _ in false }

  // MARK: Book

  func testARangeIsGivenBackOnlyByItsOwnAnswerWithNoneAfterIt() throws {
    var book = DewRefBook()
    let a = try XCTUnwrap(book.reserve())
    XCTAssertEqual(a.start, 1)
    XCTAssertEqual(book.nextStart, 1 + DewRefBook.callRange, "fenced while it runs")
    book.answered(a, next: 11)
    XCTAssertEqual(book.nextStart, 11, "its answer gives back what it didn't use")
    // Two at once: the first's answer can't give back what the second may be using.
    let b = try XCTUnwrap(book.reserve()), c = try XCTUnwrap(book.reserve())
    XCTAssertEqual(c.start, b.ceiling)
    book.answered(b, next: 15)
    XCTAssertEqual(book.nextStart, c.ceiling)
    // No answer (failed, cancelled): its range stays used.
    var lost = DewRefBook()
    _ = lost.reserve()
    let after = try XCTUnwrap(lost.reserve())
    XCTAssertEqual(after.start, 1 + DewRefBook.callRange)
  }

  func testTheSavedMarkMovesInBlocksAndALaunchStartsPastIt() throws {
    var book = DewRefBook(saving: true, saved: nil)
    XCTAssertNil(book.reserve(), "nothing is given past a mark that isn't saved")
    let first = try XCTUnwrap(book.markToSave)
    book.didSave(first)
    XCTAssertNil(book.markToSave, "room for a while now")
    let r = try XCTUnwrap(book.reserve())
    XCTAssertLessThanOrEqual(r.ceiling, first, "no range past the saved mark")
    book.answered(r, next: 41)
    // The next launch starts where this one's saved mark is: nothing given before can come again.
    let next = DewRefBook(saving: true, saved: first)
    XCTAssertEqual(next.nextStart, first)
    XCTAssertGreaterThan(next.nextStart, 40)
  }

  // MARK: Allocator (F5: overlaps, with a controlled clock)

  func testALateAnswerAfterTheSkipOverlapsNothing() async throws {
    let refs = DewRefAllocator(waitFor: Self.lapsed)
    let pageA = Page(), pageB = Page()
    var resumeA: CheckedContinuation<Void, Never>?
    var givenA = Set<Int>()
    let a = Task { @MainActor in
      _ = try await refs.giving { start, ceiling in
        await withCheckedContinuation { resumeA = $0 }
        // Its page answers after the next call went on without it: what it numbers is still its own range.
        let (numbers, next) = pageA.number(30, start: start, ceiling: ceiling)
        givenA = self.given(numbers)
        return ["next": next]
      }
    }
    while resumeA == nil { await Task.yield() }
    let answerB = try await refs.giving { start, ceiling in
      let (numbers, next) = pageB.number(30, start: start, ceiling: ceiling)
      return ["next": next, "numbers": Array(self.given(numbers))]
    }
    let givenB = Set((answerB as? [String: Any])?["numbers"] as? [Int] ?? [])
    resumeA?.resume()
    _ = try await a.value
    XCTAssertEqual(givenA.count, 30)
    XCTAssertEqual(givenB.count, 30)
    XCTAssertTrue(givenA.isDisjoint(with: givenB), "\(givenA.sorted().prefix(3)) and \(givenB.sorted().prefix(3))")
    let c = try await refs.giving { start, _ in ["next": start, "start": start] }
    XCTAssertGreaterThan((c as? [String: Any])?["start"] as? Int ?? 0, givenB.max() ?? 0, "the late answer didn't take the count back")
  }

  func testALateAllocationCantCrossIntoTheNextRange() async throws {
    let refs = DewRefAllocator(waitFor: Self.lapsed)
    let pageA = Page(), pageB = Page()
    var resumeA: CheckedContinuation<Void, Never>?
    var numbersA: [Int?] = []
    let a = Task { @MainActor in
      _ = try await refs.giving { start, ceiling in
        await withCheckedContinuation { resumeA = $0 }
        // Late, and wanting more than its range: past the ceiling a node gets no ref, never one the next call has.
        let (numbers, next) = pageA.number(DewRefBook.callRange + 5, start: start, ceiling: ceiling)
        numbersA = numbers
        return ["next": next]
      }
    }
    while resumeA == nil { await Task.yield() }
    var givenB = Set<Int>()
    _ = try await refs.giving { start, ceiling in
      let (numbers, next) = pageB.number(10, start: start, ceiling: ceiling)
      givenB = self.given(numbers)
      return ["next": next]
    }
    resumeA?.resume()
    _ = try await a.value
    XCTAssertEqual(numbersA.filter { $0 == nil }.count, 5, "the ones past its range have none")
    XCTAssertTrue(given(numbersA).isDisjoint(with: givenB))
  }

  func testACancelledCallsNumbersAreNeverGivenAgain() async throws {
    let store = MemoryStore()
    let refs = DewRefAllocator(waitFor: Self.patient)
    refs.use(store.store)
    let page = Page(), other = Page()
    var givenA = Set<Int>()
    // The page numbered nodes, then the answer was lost (the tool left, the call was cancelled).
    let a = Task { @MainActor in
      _ = try await refs.giving { start, ceiling in
        givenA = self.given(page.number(12, start: start, ceiling: ceiling).refs)
        throw CancellationError()
      }
    }
    _ = try? await a.value
    XCTAssertEqual(givenA.count, 12)
    var givenB = Set<Int>()
    _ = try await refs.giving { start, ceiling in
      let (numbers, next) = other.number(12, start: start, ceiling: ceiling)
      givenB = self.given(numbers)
      return ["next": next]
    }
    XCTAssertTrue(givenA.isDisjoint(with: givenB), "\(givenA.sorted().prefix(3)) and \(givenB.sorted().prefix(3))")
    // And after a restart: the next launch starts past both, the lost answer's numbers too.
    let relaunched = DewRefAllocator(waitFor: Self.patient)
    relaunched.use(store.store)
    var givenC = Set<Int>()
    _ = try await relaunched.giving { start, ceiling in
      let (numbers, next) = Page().number(5, start: start, ceiling: ceiling)
      givenC = self.given(numbers)
      return ["next": next]
    }
    XCTAssertGreaterThan(givenC.min() ?? 0, max(givenA.max() ?? 0, givenB.max() ?? 0))
  }

  func testCallsInARowNumberDenselyAndSaveRarely() async throws {
    let store = MemoryStore()
    let refs = DewRefAllocator(waitFor: Self.patient)
    refs.use(store.store)
    let page = Page()
    var all: [Int] = []
    for _ in 0..<20 {
      _ = try await refs.giving { start, ceiling in
        let (numbers, next) = page.number(7, start: start, ceiling: ceiling)
        all += numbers.compactMap { $0 }
        return ["next": next]
      }
    }
    XCTAssertEqual(all, Array(1...140), "each call goes on where the one before stopped")
    XCTAssertEqual(store.saves, 1, "one block covers them all")
    XCTAssertGreaterThan(store.mark ?? 0, 140)
  }

  func testNoRefsWhenTheMarkCantBeSaved() async {
    let store = MemoryStore()
    store.fails = true
    let refs = DewRefAllocator(waitFor: Self.patient)
    refs.use(store.store)
    var ran = false
    do {
      _ = try await refs.giving { _, _ in ran = true; return [:] }
      XCTFail("gave refs past an unsaved mark")
    } catch {
      XCTAssertTrue(error is DewRefAllocator.SaveFailed)
    }
    XCTAssertFalse(ran, "the page call didn't run")
  }

  func testTheFileStoreKeepsTheMark() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("dew-ref-mark")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = DewRefAllocator.fileStore(url)
    XCTAssertNil(try store.load(), "none yet: a new profile")
    try store.save(1_000_001)
    try store.save(2_000_001)
    XCTAssertEqual(try store.load(), 2_000_001)
    // A mark that's there but can't be read gives no refs: a count started again would give numbers given before.
    for bad in ["0", "-5", "\(Int.max)", "garbled"] {
      try Data(bad.utf8).write(to: url)
      XCTAssertThrowsError(try store.load(), bad)
    }
    let refs = DewRefAllocator(waitFor: Self.patient)
    refs.use(store)
    do {
      _ = try await refs.giving { _, _ in [:] }
      XCTFail("gave refs with an unreadable mark")
    } catch let failed as DewRefAllocator.SaveFailed {
      XCTAssertTrue(failed.unreadable)
    }
  }

  func testACallGivenUpOnBeforeItsTurnTakesNoRange() async {
    let refs = DewRefAllocator(waitFor: Self.patient)
    var ran = false
    let call = Task { @MainActor in _ = try await refs.giving { _, _ in ran = true; return [:] } }
    call.cancel()
    _ = try? await call.value
    XCTAssertFalse(ran)
    XCTAssertEqual(refs.book.nextStart, 1, "no range burnt for it")
  }

  // MARK: Readings (F4)

  func reading(_ name: String, role: String = "button") -> DewRefReading { DewRefReading(role: role, name: name) }

  func check(_ readings: DewRefReadings, _ ref: Int, now: DewRefReading, key: String = "k") -> String? {
    readings.check(ref, key: key, now: now, tab: "ab12", nothing: "nothing was pressed")
  }

  func testARefThatNowReadsAsSomethingElseIsRefused() {
    var readings = DewRefReadings()
    readings.delivered([12: reading("Add to cart"), 13: reading("12", role: "link"), 14: reading("Save  changes"), 15: reading("Open the menu", role: "clickable"),
                        16: reading("Cart (3)")], key: "k")
    // A recycled row: same node, another item.
    XCTAssertEqual(check(readings, 12, now: reading("Remove")), #"@12 now reads "Remove" (was "Add to cart"): nothing was pressed (run dew snapshot --tab ab12)"#)
    // A recycled numeric label: digits count.
    XCTAssertNotNil(check(readings, 13, now: reading("13", role: "link")))
    XCTAssertEqual(check(readings, 13, now: reading("12", role: "button")), #"@13 now reads button "12" (was link "12"): nothing was pressed (run dew snapshot --tab ab12)"#,
                   "a role change says the roles")
    // White space alone isn't a change.
    XCTAssertNil(check(readings, 14, now: reading(" Save\nchanges ")))
    // A generic clickable div, as listed.
    XCTAssertNil(check(readings, 15, now: reading("Open the menu", role: "clickable")))
    // A counter: refused once, then fine after a look again gives its new name.
    XCTAssertNotNil(check(readings, 16, now: reading("Cart (4)")))
    readings.delivered([16: reading("Cart (4)")], key: "k")
    XCTAssertNil(check(readings, 16, now: reading("Cart (4)")))
    // A ref no output gave this caller in this document isn't checked.
    XCTAssertNil(check(readings, 99, now: reading("Anything")))
    XCTAssertNil(check(readings, 12, now: reading("Remove"), key: "another caller, page or document"))
  }

  func testTheLastOutputThatGaveARefSetsWhatItReadsAs() {
    var readings = DewRefReadings()
    // A snapshot, then `dew elements` with the new name, then a click.
    readings.delivered([7: reading("Follow")], key: "k")
    readings.delivered([7: reading("Following")], key: "k")
    XCTAssertNil(check(readings, 7, now: reading("Following")))
    XCTAssertNotNil(check(readings, 7, now: reading("Follow")))
  }

  /// A cut answer gives only the refs whose own rows are all inside what it sent: never one only named elsewhere (a
  /// label, a title, a range), nor one whose row the cut split.
  func testACutAnswerGivesOnlyTheRowsThatWentWhole() {
    let rows = [52: 30..<55, 53: 56..<90, 65: 91..<115]
    XCTAssertEqual(DewRefReadings.given([52, 53, 65], rows: rows, window: nil), [52, 53, 65], "a whole answer gives all")
    XCTAssertEqual(DewRefReadings.given([52, 53, 65], rows: rows, window: 0..<100), [52, 53], "@65's row was split")
    XCTAssertEqual(DewRefReadings.given([52, 53, 65], rows: rows, window: 40..<200), [53, 65], "--offset past @52's start")
    XCTAssertEqual(DewRefReadings.given([9], rows: rows, window: 0..<200), [], "no row: not given by a cut answer")
    // JSON records are found in order, so one that repeats an earlier row's text is placed after it.
    let answer = #"{"a":[{"ref":7},{"ref":8},{"ref":7}]}"#
    XCTAssertEqual(DewRefReadings.rows(of: [(7, #"{"ref":7}"#), (8, #"{"ref":8}"#)], in: answer), [7: 6..<15, 8: 16..<25])
  }


  func testReadingsAreKeptForALimitedNumberOfDocuments() {
    var readings = DewRefReadings()
    for i in 0...DewRefReadings.documents { readings.delivered([1: reading("A")], key: "doc\(i)") }
    XCTAssertNil(readings.reading(1, key: "doc0"), "the oldest went")
    XCTAssertNotNil(readings.reading(1, key: "doc\(DewRefReadings.documents)"))
    readings.forget { $0 == "doc\(DewRefReadings.documents)" }
    XCTAssertNil(readings.reading(1, key: "doc\(DewRefReadings.documents)"))
  }

  // MARK: Document changes (F2)

  func testADocumentChangeIsToldByItsIdNotItsAddress() {
    typealias Look = DewDocumentChange.Look
    XCTAssertNil(DewDocumentChange.between("a", Look(doc: "a")), "same document (a same-page route too)")
    XCTAssertEqual(DewDocumentChange.between("a", Look(doc: "b", fresh: true)), .new)
    XCTAssertEqual(DewDocumentChange.between("a", Look(doc: "b", fresh: false, hasRefs: false)), .new,
                   "seen before but with no refs: nothing of it to keep")
    XCTAssertEqual(DewDocumentChange.between("a", Look(doc: "b", hasRefs: true, shown: true)), .restored, "back from the back-forward cache")
    XCTAssertEqual(DewDocumentChange.between("a", Look(doc: "b", fresh: false, hasRefs: true)), .new,
                   "a registry made in a new document meanwhile (another caller's snapshot) isn't a restore")
    XCTAssertEqual(DewDocumentChange.between("a", Look(doc: "b", hasRefs: false, shown: true)), .new, "restored with no refs: none of them to keep")
    XCTAssertEqual(DewDocumentChange.between(nil, Look(doc: "b", fresh: true)), .new, "no document before (a page not loaded yet)")
    XCTAssertEqual(DewDocumentChange.between(nil, Look(doc: "b")), .new, "even if another caller looked at it first")
    XCTAssertNil(DewDocumentChange.between("a", nil), "no look after: nothing said")
    XCTAssertEqual(DewDocumentChange.new.line(tab: "ab12"), "new page: refs from before are stale; run dew snapshot --tab ab12")
    XCTAssertEqual(DewDocumentChange.restored.line(tab: "ab12"), "restored earlier page: its earlier refs still work; run dew snapshot --tab ab12")
    XCTAssertEqual(Look(json: ["doc": "x", "fresh": true, "refs": false, "shown": false]), Look(doc: "x", fresh: true))
  }

  func testTheDocumentLookKeepsOneIdPerDocument() throws {
    let page = Page()
    func look() -> DewDocumentChange.Look? {
      let json = page.context.evaluateScript("JSON.stringify(\(DewRefRegistry.lookScript(sinceMs: nil)))")?.toString() ?? ""
      return DewDocumentChange.Look(json: try? JSONSerialization.jsonObject(with: Data(json.utf8)))
    }
    let first = try XCTUnwrap(look())
    XCTAssertTrue(first.fresh)
    XCTAssertFalse(first.hasRefs)
    _ = page.number(2, start: 1, ceiling: 100)
    let second = try XCTUnwrap(look())
    XCTAssertEqual(second.doc, first.doc, "the registry made after takes the same id")
    XCTAssertFalse(second.fresh)
    XCTAssertTrue(second.hasRefs)
  }
}
