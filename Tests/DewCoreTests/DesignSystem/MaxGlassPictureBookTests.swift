import CoreGraphics
import CoreImage
import XCTest
@testable import DewCore

/// The wallpaper glass's picture bookkeeping (`MaxGlassPictureBook`, `MaxGlassWallpaper`): one glaze per picture at a
/// time, a result no window wants any more is dropped, the pair a window shows is never evicted and the rest go least
/// recently used first; the glaze itself runs off the main thread, and the glaze queue holds one renderer only while
/// it has batches (`MaxGlassRenderers`). Runs with `make test` (and the lab's `make test GLASS=lab`).
final class MaxGlassPictureBookTests: XCTestCase {
  /// Keys are names; a key's other key look is the name with a `'` (and back); its family (screen and desktop) is the
  /// part before a `/` (`pic/dark` and `pic/light'` are one family), or the name without its `'`.
  private func book(cap: Int = 4) -> MaxGlassPictureBook<String, Int> {
    MaxGlassPictureBook(cap: cap, sibling: { $0.hasSuffix("'") ? String($0.dropLast()) : $0 + "'" },
                        family: { AnyHashable(String($0.split(separator: "/").first ?? "").replacingOccurrences(of: "'", with: "")) })
  }

  func testOneGlazePerKeyInFlight() {
    var b = book()
    b.want("a", by: "window 1")
    XCTAssertTrue(b.begin("a"))
    XCTAssertFalse(b.begin("a"), "a miss whose picture is already being made doesn't glaze it again")
    b.want("a", by: "window 2")
    XCTAssertFalse(b.begin("a"), "nor for a second window")
    XCTAssertTrue(b.begin("a'"), "the other key look is its own glaze")
    XCTAssertTrue(b.land("a", 1))
    XCTAssertFalse(b.inFlight.contains("a"))
    XCTAssertFalse(b.begin("a"), "made: nothing to glaze")
    XCTAssertEqual(b.value("a"), 1)
  }

  func testStaleResultIsDroppedNotStored() {
    var b = book()
    b.want("old/dark", by: "window")
    XCTAssertTrue(b.begin("old/dark"))
    XCTAssertTrue(b.begin("old/dark'"))
    b.want("new/dark", by: "window")   // the wallpaper (or screen) changed while both were being made
    XCTAssertFalse(b.land("old/dark", 1))
    XCTAssertFalse(b.land("old/dark'", 2))
    XCTAssertFalse(b.contains("old/dark"))
    XCTAssertFalse(b.contains("old/dark'"))
    XCTAssertTrue(b.inFlight.isEmpty, "a dropped glaze no longer counts as being made")
    XCTAssertTrue(b.begin("old/dark"), "wanted again later: glazed again")
  }

  func testAnAppearanceFlickerKeepsTheGlaze() {
    var b = book()
    b.want("pic/dark", by: "window")
    XCTAssertTrue(b.begin("pic/dark"))
    XCTAssertTrue(b.begin("pic/dark'"))
    b.want("pic/light", by: "window")   // SwiftUI applies the appearance: dark → light → dark
    XCTAssertTrue(b.land("pic/dark", 1), "same screen and desktop: kept, not dropped and redone")
    XCTAssertTrue(b.land("pic/dark'", 2))
    b.want("pic/dark", by: "window")
    XCTAssertFalse(b.begin("pic/dark"), "made: nothing to glaze again")
    XCTAssertEqual(b.value("pic/dark"), 1)
  }

  func testTheFirstPictureMadeStays() {
    var b = book()
    b.want("a", by: "window")
    XCTAssertTrue(b.begin("a"))
    XCTAssertTrue(b.land("a", 1), "a first show that stopped waiting glazed it itself")
    XCTAssertFalse(b.land("a", 2), "the background one landing after is dropped as made already")
    XCTAssertEqual(b.value("a"), 1)
  }

  func testACancelledGlazeCanBeAskedAgain() {
    var b = book()
    b.want("a", by: "window")
    XCTAssertTrue(b.begin("a"))
    b.cancel("a")   // a background glaze that failed once: not stored, tried again
    XCTAssertFalse(b.contains("a"))
    XCTAssertTrue(b.begin("a"))
  }

  /// The looks a launch prewarms follow the saved theme as `Palette` resolves it, not only the Mac's appearance.
  @MainActor func testLaunchLooksFollowTheTheme() throws {
    let suite = "MaxGlassPictureBookTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func looks(_ systemIsDark: Bool) -> [Bool] { MaxGlassWallpaper.launchLooks(defaults: defaults, systemIsDark: systemIsDark) }
    XCTAssertEqual(looks(false), [false, true], "nothing saved: Magic, the Mac's look first, then the other")
    defaults.set("dark", forKey: Preferences.Keys.colorScheme)
    XCTAssertEqual(looks(false), [true], "the Dark theme on a light Mac")
    defaults.set("light", forKey: Preferences.Keys.colorScheme)
    XCTAssertEqual(looks(true), [false])
    defaults.set("system", forKey: Preferences.Keys.colorScheme)
    XCTAssertEqual(looks(true), [true])
    defaults.set("magic", forKey: Preferences.Keys.colorScheme)
    XCTAssertEqual(looks(true), [true, false])
    defaults.set("custom", forKey: Preferences.Keys.colorScheme)
    var theme = CustomTheme.default
    theme.appearance = .dark
    defaults.set(try JSONEncoder().encode(theme), forKey: Preferences.Keys.customTheme)
    XCTAssertEqual(looks(false), [true], "a Custom theme fixed dark")
    theme.appearance = .auto
    defaults.set(try JSONEncoder().encode(theme), forKey: Preferences.Keys.customTheme)
    XCTAssertEqual(looks(false), [false])
  }

  func testAWindowThatLeftWantsNothing() {
    var b = book()
    b.want("a", by: "window")
    XCTAssertTrue(b.begin("a"))
    b.unwant("window")
    XCTAssertFalse(b.land("a", 1))
    XCTAssertEqual(b.count, 0)
  }

  func testOtherKeyLookOfAWantedPictureIsKept() {
    var b = book()
    b.want("a", by: "window")
    XCTAssertTrue(b.begin("a'"))
    XCTAssertTrue(b.land("a'", 2), "the other key look is made for the window that wants its pair")
    XCTAssertEqual(b.value("a'"), 2)
  }

  func testEvictionKeepsTheShowingPairAndDropsTheLeastRecentlyUsed() {
    var b = book(cap: 4)
    b.want("show", by: "window")
    for key in ["show", "show'"] { XCTAssertTrue(b.begin(key)); XCTAssertTrue(b.land(key, 0)) }
    // Other pictures, each wanted for a moment by a second window, then left.
    for (i, key) in ["p", "q", "r", "s", "t"].enumerated() {
      b.want(key, by: "other")
      XCTAssertTrue(b.begin(key))
      XCTAssertTrue(b.land(key, i + 1))
      if key == "q" { _ = b.value("p") }   // p used again: q is now older than p
      b.unwant("other")
    }
    // r evicts q (p was used after it), s evicts p, t evicts r: one at a time, never all.
    XCTAssertEqual(b.count, 4)
    XCTAssertTrue(b.contains("show"), "the picture a window shows is never evicted")
    XCTAssertTrue(b.contains("show'"), "nor its other key look")
    XCTAssertTrue(b.contains("s"))
    XCTAssertTrue(b.contains("t"), "the newest stays")
    for gone in ["p", "q", "r"] { XCTAssertFalse(b.contains(gone), "\(gone): least recently used, evicted") }
  }

  func testWantedPicturesMayGoPastTheCapRatherThanBeEvicted() {
    var b = book(cap: 2)
    for window in ["1", "2", "3"] {
      b.want("w\(window)", by: window)
      XCTAssertTrue(b.begin("w\(window)"))
      XCTAssertTrue(b.land("w\(window)", 0))
    }
    XCTAssertEqual(b.count, 3, "three windows on three screens each keep theirs")
    b.unwant("1")
    b.want("w4", by: "4")
    XCTAssertTrue(b.begin("w4"))
    XCTAssertTrue(b.land("w4", 0))
    XCTAssertFalse(b.contains("w1"), "once nobody shows it, it goes")
    XCTAssertEqual(b.count, 3)
  }

  /// Pictures glazed ahead for other Spaces are stored but never pinned: past the cap they go least recently used first,
  /// while the pair a window shows stays.
  func testPicturesGlazedAheadObeyTheCap() {
    var b = book(cap: 3)
    b.want("show", by: "window")
    for key in ["show", "show'"] { XCTAssertTrue(b.begin(key)); XCTAssertTrue(b.land(key, 0)) }
    for (i, key) in ["a", "b", "c"].enumerated() {
      b.want(key, by: "space \(key)", ahead: true)
      XCTAssertTrue(b.begin(key))
      XCTAssertTrue(b.land(key, i + 1), "a desktop wanted ahead is stored")
    }
    XCTAssertEqual(b.count, 3, "the cap holds: glazed-ahead pictures aren't pinned")
    XCTAssertTrue(b.contains("show") && b.contains("show'"), "the pair a window shows is never evicted")
    XCTAssertTrue(b.contains("c"), "the newest glazed ahead stays")
    XCTAssertFalse(b.kept.contains("c"))
    // Wanted for real (the window moved there): pinned from then on.
    b.want("c", by: "space c")
    XCTAssertTrue(b.kept.contains("c"))
  }

  /// The glaze runs on background threads at once, all sharing one renderer (as the queue's batches share
  /// `MaxGlassWallpaper.renderers`'), and gives the picture back at its size.
  func testGlazeOffTheMainThreadInParallel() throws {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
    let image = try XCTUnwrap(ctx.makeImage())
    let sizes = Sizes()
    let done = expectation(description: "glazed")
    let input = UncheckedImage(image: image, space: space, renderer: MaxGlassWallpaper.makeContext(for: space))
    DispatchQueue.global(qos: .userInitiated).async {
      DispatchQueue.concurrentPerform(iterations: 8) { i in
        let made = MaxGlassWallpaper.glaze(input.image, dark: i % 2 == 0, key: i % 4 < 2, space: input.space,
                                           context: input.renderer)
        sizes.add((Thread.isMainThread ? "main " : "") + (made.map { "\($0.width)×\($0.height)" } ?? "nil"))
      }
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    XCTAssertEqual(sizes.all, Array(repeating: "64×40", count: 8))
  }

  /// A picture outlives its renderer: glazed by one cleared and released at once (as the last pending batch does), it
  /// has the bytes a renderer still held gives.
  func testAPictureOutlivesItsRenderer() throws {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for x in 0..<8 {
      ctx.setFillColor(CGColor(red: CGFloat(x) / 7, green: 0.3, blue: 1 - CGFloat(x) / 7, alpha: 1))
      ctx.fill(CGRect(x: x * 8, y: 0, width: 8, height: 40))
    }
    let image = try XCTUnwrap(ctx.makeImage())
    let live = MaxGlassWallpaper.makeContext(for: space)
    for dark in [true, false] {
      for key in [true, false] {
        var released: CGImage?
        weak var gone: CIContext?
        autoreleasepool {
          let renderer = MaxGlassWallpaper.makeContext(for: space)
          gone = renderer
          released = MaxGlassWallpaper.glaze(image, dark: dark, key: key, space: space, context: renderer)
          renderer.clearCaches()
        }
        XCTAssertNil(gone, "the renderer is released")
        let kept = try XCTUnwrap(MaxGlassWallpaper.glaze(image, dark: dark, key: key, space: space, context: live))
        XCTAssertEqual(try bytes(XCTUnwrap(released)), try bytes(kept), "dark \(dark) key \(key)")
      }
    }
  }

  private func bytes(_ image: CGImage) throws -> [UInt8] {
    var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let ctx = try XCTUnwrap(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: XCTUnwrap(image.colorSpace),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return data
  }

  // MARK: The queue's renderer (`MaxGlassRenderers`)

  private final class Fake {
    let space: CGColorSpace
    init(_ space: CGColorSpace) { self.space = space }
  }

  private final class Made: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [CGColorSpace] = [], released: [CGColorSpace] = []
    func make(_ space: CGColorSpace) -> Fake { lock.lock(); made.append(space); lock.unlock(); return Fake(space) }
    func release(_ fake: Fake) { lock.lock(); released.append(fake.space); lock.unlock() }
    /// Renderers set up, then released.
    var counts: [Int] { lock.lock(); defer { lock.unlock() }; return [made.count, released.count] }
  }

  private func renderers() -> (MaxGlassRenderers<Fake>, Made) {
    let made = Made()
    return (MaxGlassRenderers(make: { made.make($0) }, release: { made.release($0) }), made)
  }

  private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  private let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

  /// Batches queued together (a Light/Dark flip, a Space change: several in one main-thread turn) share one renderer,
  /// released when the last one is done; the setup time goes to the batch that set it up.
  func testQueuedBatchesShareOneRendererReleasedWhenIdle() {
    let (r, made) = renderers()
    for _ in 0..<4 { r.enqueue(space: sRGB) }
    XCTAssertEqual(r.count, 4)
    var seen: [ObjectIdentifier] = [], setups: [Double] = []
    for i in 0..<4 {
      r.batch(space: sRGB, needed: true) { renderer, setup in
        seen.append(ObjectIdentifier(renderer!))
        setups.append(setup)
      }
      XCTAssertEqual(r.count, 3 - i)
      XCTAssertEqual(r.holds, i < 3, "held while batches are pending, released after the last")
    }
    XCTAssertEqual(Set(seen).count, 1)
    XCTAssertTrue(setups[0] >= 0 && setups.dropFirst().allSatisfy { $0 == 0 }, "\(setups)")
    XCTAssertEqual(made.counts, [1, 1])
    // Idle, then a new batch: a fresh renderer, released again.
    r.enqueue(space: sRGB)
    r.batch(space: sRGB, needed: true) { renderer, _ in XCTAssertNotNil(renderer) }
    XCTAssertEqual(made.counts, [2, 2])
    XCTAssertFalse(r.holds)
  }

  /// A batch queued while another runs (a flip and its flip-back) keeps the renderer for it.
  func testABatchQueuedMeanwhileKeepsTheRenderer() {
    let (r, made) = renderers()
    r.enqueue(space: sRGB)
    r.batch(space: sRGB, needed: true) { _, _ in r.enqueue(space: sRGB) }
    XCTAssertTrue(r.holds)
    r.batch(space: sRGB, needed: true) { _, setup in XCTAssertEqual(setup, 0) }
    XCTAssertEqual(made.counts, [1, 1])
    XCTAssertFalse(r.holds)
    XCTAssertEqual(r.count, 0)
  }

  /// Two screens with their own colour spaces (a MacBook and an external display) queue their batches interleaved
  /// (A, B, A, B: every screen's likely look first): each space keeps its own renderer while its batches are pending, so
  /// 2 setups, not one at every switch, and each is released when its own last batch is done.
  func testTwoColourSpacesInterleavedSetUpOneRendererEach() {
    let (r, made) = renderers()
    let order = [sRGB, p3, sRGB, p3]
    for space in order { r.enqueue(space: space) }
    var spaces: [CGColorSpace] = [], ids: [ObjectIdentifier] = [], setups: [Double] = []
    for space in order {
      r.batch(space: space, needed: true) { renderer, setup in
        spaces.append(renderer!.space); ids.append(ObjectIdentifier(renderer!)); setups.append(setup)
      }
    }
    XCTAssertEqual(spaces.map { $0 === p3 }, [false, true, false, true], "each batch gets its own space's renderer")
    XCTAssertEqual(ids[0], ids[2]); XCTAssertEqual(ids[1], ids[3])
    XCTAssertEqual(Array(setups.dropFirst(2)), [0, 0], "the second batch of each space sets nothing up: \(setups)")
    XCTAssertEqual(made.counts, [2, 2], "2 setups, not 4; both released at the end")
    XCTAssertEqual(r.count, 0)
    XCTAssertFalse(r.holds)
  }

  /// A space's renderer goes when its own batches are done, while another space's still pending keeps its own.
  func testAColourSpaceDoneReleasesOnlyItsRenderer() {
    let (r, made) = renderers()
    r.enqueue(space: sRGB); r.enqueue(space: p3); r.enqueue(space: p3)
    r.batch(space: p3, needed: true) { _, _ in }
    XCTAssertEqual(r.held, 1)
    r.batch(space: sRGB, needed: true) { _, _ in }
    XCTAssertEqual(made.counts, [2, 1], "sRGB's released, p3's kept for its pending batch")
    XCTAssertEqual(r.held, 1)
    r.batch(space: p3, needed: true) { _, setup in XCTAssertEqual(setup, 0) }
    XCTAssertEqual(made.counts, [2, 2])
    XCTAssertEqual(r.count, 0)
    XCTAssertEqual(r.held, 0)
  }

  /// A desktop that couldn't be read (`needed` false) sets up no renderer, but its batch still counts down: its keys
  /// still land as failed, for the retry.
  func testAnUnreadableDesktopSetsUpNoRenderer() {
    let (r, made) = renderers()
    r.enqueue(space: sRGB); r.enqueue(space: sRGB)
    var ran = 0
    r.batch(space: sRGB, needed: false) { renderer, setup in XCTAssertNil(renderer); XCTAssertEqual(setup, 0); ran += 1 }
    XCTAssertEqual(made.counts, [0, 0])
    r.batch(space: sRGB, needed: false) { _, _ in ran += 1 }
    XCTAssertEqual(ran, 2)
    XCTAssertEqual(r.count, 0)
    XCTAssertEqual(made.counts, [0, 0])
  }

  /// On-disk wallpaper glaze cache: preserves pixels and colour space across round-trip, invalidates on any base/look
  /// change (while sharing `c3` non-key with `c2` non-key), ignores corrupt files safely, and prunes past `maxFiles`.
  func testDiskCacheRoundTripInvalidationCorruptionAndPruning() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MaxGlassDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cache = MaxGlassWallpaper.DiskCache(directory: dir, maxFiles: 2)

    let ctx = try XCTUnwrap(CGContext(data: nil, width: 32, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: p3,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for x in 0..<8 {
      ctx.setFillColor(CGColor(colorSpace: p3, components: [CGFloat(x) / 7, 0.25, 1 - CGFloat(x) / 7, 1])!)
      ctx.fill(CGRect(x: x * 4, y: 0, width: 4, height: 20))
    }
    let image = try XCTUnwrap(ctx.makeImage())
    let stamp1 = MaxGlassDesktop.FileStamp(size: 1234, inode: 42, modified: 100, changed: 100)
    let stamp2 = MaxGlassDesktop.FileStamp(size: 1234, inode: 42, modified: 100, changed: 200)
    let base1 = MaxGlassWallpaper.Base(screen: 1, source: "picture /a.heic", file: stamp1,
                                       size: CGSize(width: 1512, height: 982), scale: 2,
                                       space: MaxGlassWallpaper.spaceID(p3))
    let key1 = MaxGlassWallpaper.Key(base: base1, dark: true, key: false, colour: .run4Spatial)

    XCTAssertNil(cache.load(for: key1, colorSpace: p3))
    cache.save(image, for: key1)
    let loaded = try XCTUnwrap(cache.load(for: key1, colorSpace: p3))
    XCTAssertEqual(loaded.width, 32)
    XCTAssertEqual(loaded.height, 20)
    XCTAssertEqual(try bytes(loaded), try bytes(image))

    // Screen displayID changes don't invalidate; c3 non-key shares c2 non-key.
    let diffScreen = MaxGlassWallpaper.Key(
      base: MaxGlassWallpaper.Base(screen: 99, source: base1.source, file: stamp1, size: base1.size, scale: base1.scale, space: base1.space),
      dark: true, key: false, colour: .run4)
    XCTAssertNotNil(cache.load(for: diffScreen, colorSpace: p3), "same desktop on another displayID and c3/c2 non-key share the cache entry")

    // Any change to file stamp, dark, key, size, scale, or colour space misses.
    let diffStamp = MaxGlassWallpaper.Key(
      base: MaxGlassWallpaper.Base(screen: 1, source: base1.source, file: stamp2, size: base1.size, scale: base1.scale, space: base1.space),
      dark: true, key: false, colour: .run4Spatial)
    XCTAssertNil(cache.load(for: diffStamp, colorSpace: p3))
    XCTAssertNil(cache.load(for: key1.otherLook, colorSpace: p3))
    XCTAssertNil(cache.load(for: MaxGlassWallpaper.Key(base: base1, dark: false, key: false, colour: .run4Spatial), colorSpace: p3))

    // Corrupt / truncated files fail gracefully.
    let corruptKey = MaxGlassWallpaper.Key(base: base1, dark: false, key: true, colour: .run4Spatial)
    try Data("MGWPCCH1\0\0\0\0bad".utf8).write(to: cache.fileURL(for: corruptKey))
    XCTAssertNil(cache.load(for: corruptKey, colorSpace: p3))
    try? FileManager.default.removeItem(at: cache.fileURL(for: corruptKey))

    // Pruning caps file count to maxFiles (2), keeping the newest writes. Use a fresh subdirectory so the
    // background access-time touch queued by `cache.load(for: diffScreen, ...)` above cannot race with `setAttributes`.
    let pruneDir = dir.appendingPathComponent("prune", isDirectory: true)
    try FileManager.default.createDirectory(at: pruneDir, withIntermediateDirectories: true)
    let pruneCache = MaxGlassWallpaper.DiskCache(directory: pruneDir, maxFiles: 2)
    let key2 = key1.otherLook
    let key3 = MaxGlassWallpaper.Key(base: base1, dark: false, key: false, colour: .run4Spatial)
    pruneCache.save(image, for: key1)
    try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30)], ofItemAtPath: pruneCache.fileURL(for: key1).path)
    pruneCache.save(image, for: key2)
    try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10)], ofItemAtPath: pruneCache.fileURL(for: key2).path)
    pruneCache.save(image, for: key3)
    let remaining = (try? FileManager.default.contentsOfDirectory(atPath: pruneDir.path))?.filter { $0.hasSuffix(".mgwp") } ?? []
    XCTAssertEqual(remaining.count, 2)
    XCTAssertNil(pruneCache.load(for: key1, colorSpace: p3), "oldest entry pruned")
    XCTAssertNotNil(pruneCache.load(for: key2, colorSpace: p3))
    XCTAssertNotNil(pruneCache.load(for: key3, colorSpace: p3))
  }

  private struct UncheckedImage: @unchecked Sendable { let image: CGImage; let space: CGColorSpace; let renderer: CIContext }

  private final class Sizes: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
  }
}
