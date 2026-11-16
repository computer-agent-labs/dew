#if DEW_MAX_GLASS
import CoreGraphics
import XCTest
@testable import DewCore

/// The wallpaper glass's picture bookkeeping (`MaxGlassPictureBook`, `MaxGlassWallpaper`): one glaze per picture at a
/// time, a result no window wants any more is dropped, the pair a window shows is never evicted and the rest go least
/// recently used first; and the glaze itself runs off the main thread. Runs with `make test GLASS=max`.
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

  /// The glaze runs on background threads at once (the reused per-colour-space context is shared) and gives the
  /// picture back at its size.
  func testGlazeOffTheMainThreadInParallel() throws {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
    let image = try XCTUnwrap(ctx.makeImage())
    let sizes = Sizes()
    let done = expectation(description: "glazed")
    let input = UncheckedImage(image: image, space: space)
    DispatchQueue.global(qos: .userInitiated).async {
      DispatchQueue.concurrentPerform(iterations: 8) { i in
        let made = MaxGlassWallpaper.glaze(input.image, dark: i % 2 == 0, key: i % 4 < 2, space: input.space)
        sizes.add((Thread.isMainThread ? "main " : "") + (made.map { "\($0.width)×\($0.height)" } ?? "nil"))
      }
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    XCTAssertEqual(sizes.all, Array(repeating: "64×40", count: 8))
  }

  private struct UncheckedImage: @unchecked Sendable { let image: CGImage; let space: CGColorSpace }

  private final class Sizes: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
  }
}
#endif
