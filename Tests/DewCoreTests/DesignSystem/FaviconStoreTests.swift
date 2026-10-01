import AppKit
import XCTest
@testable import DewCore

final class FaviconStoreTests: XCTestCase {
  private var directory: URL!
  private var store: FaviconStore!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("FaviconStoreTests-\(UUID().uuidString)", isDirectory: true)
    store = FaviconStore(directory: directory)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func url(_ s: String) -> URL { URL(string: s)! }

  func testSavedIconLoadsBack() throws {
    let favicon = url("https://example.com/favicon.ico")
    XCTAssertNil(store.load(favicon))
    XCTAssertTrue(store.save(FaviconTestImages.image(red: 1), for: favicon))
    let loaded = try XCTUnwrap(store.load(favicon))
    XCTAssertGreaterThan(try XCTUnwrap(FaviconTestImages.red(of: loaded.image)), 225)
    XCTAssertLessThan(Date().timeIntervalSince(loaded.storedAt), 60)
    let file = store.fileURL(for: favicon)
    XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
    XCTAssertEqual(file.deletingPathExtension().lastPathComponent.count, 64, "SHA-256 hex: no URL in the file name")
    XCTAssertNil(store.load(url("https://example.com/other.ico")))
  }

  func testLargeIconsAreStoredSmall() throws {
    let favicon = url("https://example.com/big.png")
    XCTAssertTrue(store.save(try XCTUnwrap(NSImage(data: FaviconTestImages.png(width: 512, height: 256))), for: favicon))
    let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: store.fileURL(for: favicon))))
    XCTAssertEqual(rep.pixelsWide, IconDecoding.maxPixelSize)
    XCTAssertEqual(rep.pixelsHigh, IconDecoding.maxPixelSize / 2)
  }

  func testOnlyWebIconsAreStored() throws {
    let image = FaviconTestImages.image()
    for s in ["data:image/png;base64,AAAA", "file:///tmp/icon.png", "chrome-extension://abc/icon.png"] {
      XCTAssertFalse(store.save(image, for: url(s)), s)
      XCTAssertNil(store.load(url(s)), s)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
  }

  func testTouchMarksAsFresh() throws {
    let favicon = url("https://example.com/favicon.ico")
    store.save(FaviconTestImages.image(), for: favicon)
    let old = Date().addingTimeInterval(-10 * 86_400)
    store.touch(favicon, now: old)
    XCTAssertEqual(try XCTUnwrap(store.load(favicon)).storedAt.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1)
    store.touch(favicon)
    XCTAssertLessThan(Date().timeIntervalSince(try XCTUnwrap(store.load(favicon)).storedAt), 60)
  }

  func testTheSameIconIsNotRewritten() throws {
    let favicon = url("https://example.com/favicon.ico")
    let image = FaviconTestImages.image(red: 1)
    store.save(image, for: favicon)
    let hourAgo = Date().addingTimeInterval(-3_600)
    store.touch(favicon, now: hourAgo)
    XCTAssertTrue(store.save(image, for: favicon), "stored")
    XCTAssertEqual(try XCTUnwrap(store.load(favicon)).storedAt.timeIntervalSince1970, hourAgo.timeIntervalSince1970, accuracy: 1,
                   "the same icon an hour later: the file isn't touched")
    let twoDaysAgo = Date().addingTimeInterval(-2 * 86_400)
    store.touch(favicon, now: twoDaysAgo)
    store.save(image, for: favicon)
    XCTAssertLessThan(Date().timeIntervalSince(try XCTUnwrap(store.load(favicon)).storedAt), 60, "a day later: dated again, for prune")
    store.touch(favicon, now: hourAgo)
    store.save(FaviconTestImages.image(red: 0, green: 0, blue: 1), for: favicon)
    let changed = try XCTUnwrap(store.load(favicon))
    XCTAssertLessThan(try XCTUnwrap(FaviconTestImages.red(of: changed.image)), 30, "another icon is written at once")
    XCTAssertLessThan(Date().timeIntervalSince(changed.storedAt), 60)
  }

  func testPruneRemovesOldThenOldestPastTheCount() throws {
    let now = Date()
    let ages: [Double] = [1, 2, 3, 4, 100]   // days
    let icons = ages.indices.map { url("https://site\($0).example/favicon.ico") }
    for (icon, age) in zip(icons, ages) {
      store.save(FaviconTestImages.image(), for: icon)
      store.touch(icon, now: now.addingTimeInterval(-age * 86_400))
    }
    XCTAssertEqual(store.prune(maxAge: 90 * 86_400, maxCount: 3, now: now), 2)
    XCTAssertEqual(icons.map { store.load($0) != nil }, [true, true, true, false, false])
    XCTAssertEqual(store.prune(now: now), 0)
  }
}
