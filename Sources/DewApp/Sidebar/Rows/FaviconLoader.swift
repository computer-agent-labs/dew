import AppKit
import DewCore
import Observation
import SwiftUI

/// Shared favicon/image cache: one observable entry per URL, decoded off the main
/// thread at ≤ 96 px (`IconDecoding`), bounded (500 entries). Rows prefer the engine-provided
/// `liveState.faviconImage`.
@MainActor
@Observable
final class FaviconLoader {
  @MainActor
  @Observable
  final class Entry {
    var image: NSImage?
    var failed = false
    init() {}
  }

  @ObservationIgnored private var entries: [URL: Entry] = [:]
  @ObservationIgnored private var order: [URL] = []
  @ObservationIgnored private let limit = 500
  @ObservationIgnored private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 10
    config.urlCache = nil   // the decoded icons are the cache (`entries`); raw responses (some several MB) aren't kept
    return URLSession(configuration: config)
  }()

  nonisolated init() {}

  /// The instance the environment hands out by default.
  nonisolated static let shared = FaviconLoader()

  /// Diagnostics (counts and sizes only): cached entries, entries with an image, and the pixels of those images'
  /// largest representations.
  var memorySummary: (entries: Int, images: Int, pixels: Int) {
    let images = entries.values.compactMap(\.image)
    let pixels = images.reduce(0) { sum, image in
      sum + (image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0)
    }
    return (entries.count, images.count, pixels)
  }

  /// The observable entry for `url`, starting a fetch the first time.
  func entry(for url: URL) -> Entry {
    if let e = entries[url] { return e }
    let e = Entry()
    entries[url] = e
    order.append(url)
    if order.count > limit, let old = order.first {
      order.removeFirst()
      entries[old] = nil
    }
    guard ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else {
      e.failed = true
      return e
    }
    let session = self.session
    Task.detached(priority: .utility) {
      let data: Data?
      if url.isFileURL {
        data = try? Data(contentsOf: url)
      } else {
        data = try? await session.data(from: url).0
      }
      // Decoded once here, off the main thread, at ≤ 96 px (IconDecoding): sites serve icons up to thousands of pixels.
      let image = data.flatMap { IconDecoding.image(from: $0) }
      await MainActor.run {
        e.image = image
        e.failed = image == nil
      }
    }
    return e
  }

  /// Google's S2 favicon service URL for a site.
  nonisolated static func faviconURL(forSite site: URL, size: Int = 64) -> URL? {
    guard let host = site.host() else { return nil }
    return URL(string: "https://www.google.com/s2/favicons?sz=\(size)&domain=\(host)")
  }
}

private struct FaviconLoaderKey: EnvironmentKey {
  static let defaultValue = FaviconLoader.shared
}

extension EnvironmentValues {
  var faviconLoader: FaviconLoader {
    get { self[FaviconLoaderKey.self] }
    set { self[FaviconLoaderKey.self] = newValue }
  }
}
