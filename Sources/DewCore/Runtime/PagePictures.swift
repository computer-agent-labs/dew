import AppKit
import Foundation

/// A picture the engine took of a shown page (`PagePictureCapturing`): a JPEG at the screen's pixels.
public struct PagePictureCapture: Sendable {
  public var jpeg: Data
  public var pixelSize: CGSize
  /// Milliseconds: asked → here; the engine's own work on the main thread once it came; decoding it off the main thread.
  public var totalMillis: Double
  public var mainMillis: Double
  public var decodeMillis: Double
  public init(jpeg: Data, pixelSize: CGSize, totalMillis: Double = 0, mainMillis: Double = 0, decodeMillis: Double = 0) {
    self.jpeg = jpeg; self.pixelSize = pixelSize
    self.totalMillis = totalMillis; self.mainMillis = mainMillis; self.decodeMillis = decodeMillis
  }
}

/// What a capture gave (`PagePictureCapturing`).
public enum PagePictureResult: Sendable {
  case picture(PagePictureCapture)
  /// Not asked: Chromium still holds this page's previous request (it can outlive the wait). Try again later.
  case busy
  /// No picture: nothing drawn in time (a window that can't draw), a private page, or the capture failed.
  case failed

  public var capture: PagePictureCapture? { if case .picture(let c) = self { return c } else { return nil } }
}

/// Browsers whose engine can take the picture a page freed to save memory shows while it comes back (`PageComebacks`).
@MainActor public protocol PagePictureCapturing: AnyObject {
  /// The page as it's shown now (`quality` 1–100).
  func capturePicture(quality: Int, timeout: TimeInterval) async -> PagePictureResult
}

/// A page's last picture, kept for its comeback after it's freed (`PageComebacks`).
public struct ComebackPicture: Equatable, Sendable {
  public var jpeg: Data
  public var pixelSize: CGSize
  /// The page's view in points when it was taken: the picture is shown at that size, from the page's top-left corner.
  public var pointSize: CGSize
  /// The page's address then.
  public var url: URL
  /// The page was at its top. A page closed to save memory comes back at its address only, at its top: only such a
  /// picture shows for it (one freed in place comes back where it was).
  public var atTop: Bool
  /// The page's own background then: under the picture, which the light sweep dims.
  public var background: RGBA?
  /// The cookie jar the page was in: only shown for the page in the same one.
  public var profile: ProfileKind?
  /// The page changed after it was taken and was hidden before the next one (`PagePictures.markStale`): it doesn't show
  /// where the page is now.
  public var isStale = false
  public var takenAt: Date

  public init(jpeg: Data, pixelSize: CGSize, pointSize: CGSize, url: URL, atTop: Bool, background: RGBA? = nil,
              profile: ProfileKind? = .shared, takenAt: Date = Date()) {
    self.jpeg = jpeg; self.pixelSize = pixelSize; self.pointSize = pointSize; self.url = url; self.atTop = atTop
    self.background = background; self.profile = profile; self.takenAt = takenAt
  }

  public var bytes: Int { jpeg.count }

  /// Of the page at `url` (the fragment aside: a same-page link doesn't change what's shown much).
  public func isOf(_ url: URL?) -> Bool {
    guard let url else { return false }
    return Self.withoutFragment(url) == Self.withoutFragment(self.url)
  }

  static func withoutFragment(_ url: URL) -> String {
    let s = url.absoluteString
    return s.firstIndex(of: "#").map { String(s[..<$0]) } ?? s
  }
}

/// The pages' last pictures, kept compressed in memory (a JPEG each, a few hundred kB) within `budget`: the least
/// recently shown page's picture goes first. Never a private page's; a page's goes when it's closed. The one owner of the
/// pictures' bytes: a freed page's comeback reads them from here, and goes when its picture does (`onRemove`).
@MainActor
public final class PagePictures {
  /// Bytes all pictures may take together.
  public var budget: Int { didSet { trim() } }
  public private(set) var totalBytes = 0
  private var pictures: [UUID: ComebackPicture] = [:]
  /// Least recently shown first.
  private var order: [UUID] = []

  /// A picture went (the budget, `remove`), not replaced by a newer one of the same page.
  var onRemove: ((UUID) -> Void)?

  public init(budget: Int = 40 << 20) {
    self.budget = budget
  }

  public var count: Int { pictures.count }
  /// The pages with a picture, least recently shown first.
  public var ids: [UUID] { order }

  public func picture(for id: UUID) -> ComebackPicture? { pictures[id] }

  /// `picture` is `id`'s page's latest: it replaces the one before and counts as just shown. A private page's is never
  /// kept (and any earlier one goes); one larger than the whole budget isn't either.
  public func store(_ picture: ComebackPicture, for id: UUID, isPrivate: Bool) {
    guard !isPrivate, picture.bytes > 0, picture.bytes <= budget else {
      remove(id)
      return
    }
    drop(id)
    pictures[id] = picture
    order.append(id)
    totalBytes += picture.bytes
    trim(keeping: id)
  }

  /// `id`'s page changed after its picture was taken and was hidden before the next one.
  public func markStale(_ id: UUID) {
    pictures[id]?.isStale = true
  }

  /// `id`'s page was shown: its picture goes last.
  public func touch(_ id: UUID) {
    guard pictures[id] != nil, let index = order.firstIndex(of: id) else { return }
    order.remove(at: index)
    order.append(id)
  }

  public func remove(_ id: UUID) {
    guard drop(id) else { return }
    onRemove?(id)
  }

  @discardableResult
  private func drop(_ id: UUID) -> Bool {
    guard let old = pictures.removeValue(forKey: id) else { return false }
    totalBytes -= old.bytes
    order.removeAll { $0 == id }
    return true
  }

  public func removeAll() {
    for id in order { remove(id) }
  }

  private func trim(keeping kept: UUID? = nil) {
    var index = 0
    while totalBytes > budget, index < order.count {
      let id = order[index]
      if id == kept { index += 1; continue }
      remove(id)
    }
  }
}
