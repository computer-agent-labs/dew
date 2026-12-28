import AppKit
import CryptoKit
import ImageIO

/// Pictures picked as workspace icons, as live sync carries them (`LiveSyncRecords`' `iconImage`): a small PNG or JPEG
/// in base64. The Mac it was picked on keeps showing the picked file; its small copy is made once, off the main thread,
/// and saved beside it, so what goes up is the same at every launch. A Mac that receives one saves it as that
/// workspace's icon file and sends those very bytes back, so two Macs never trade re-encoded copies.
@MainActor
public final class WorkspaceIconPictures {
  /// The most a picture may be, in bytes: sealed (base64 twice) it still leaves a workspace's record room under the
  /// server's 24 KB.
  public nonisolated static let maxBytes = 10 * 1024
  /// And in pixels on its long edge: what `IconDecoding` draws icons at.
  public nonisolated static let maxPixels = IconDecoding.maxPixelSize

  public enum Picture: Equatable {
    /// What goes up.
    case ready(String)
    /// Its small copy is being made; the workspace is touched once it's there.
    case making
    /// The file is gone, or isn't a picture.
    case unreadable
  }

  public enum Received: Equatable {
    /// The workspace's icon file now.
    case saved(URL)
    /// Not a picture this build takes (its size, its format, or not one at all).
    case refused
    /// It couldn't be written (a full disk): tried again later.
    case notSaved
  }

  private let directory: URL
  /// By the icon's file: a picked or received picture always gets a file name of its own.
  private var ready: [URL: String] = [:]
  private var making: [URL: Task<Void, Never>] = [:]
  private var unreadable: Set<URL> = []
  /// Small copies made this launch (tests: none for a picture that has one).
  private(set) var made = 0

  /// `dataDirectory`: the open account's data folder.
  public init(dataDirectory: URL) {
    directory = WorkspaceIconFiles.directory(in: dataDirectory)
  }

  /// What goes up for `workspace`'s icon file. The first ask for one without a small copy starts making it.
  func picture(of file: URL, for workspace: Workspace) -> Picture {
    if let text = ready[file] { return .ready(text) }
    if unreadable.contains(file) { return .unreadable }
    if making[file] != nil { return .making }
    let copy = copyFile(of: file)
    if let data = Self.read(copy) ?? Self.read(file).flatMap({ isReceived(file, $0) ? $0 : nil }) {
      let text = data.base64EncodedString()
      ready[file] = text
      return .ready(text)
    }
    making[file] = Task { [weak self, weak workspace] in
      let data = await Task.detached(priority: .utility) { () -> Data? in
        guard let original = try? Data(contentsOf: file, options: .mappedIfSafe), let small = Self.smallCopy(of: original) else { return nil }
        try? FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? small.write(to: copy, options: .atomic)
        return small
      }.value
      guard let self else { return }
      self.making[file] = nil
      if let data {
        self.made += 1
        self.ready[file] = data.base64EncodedString()
      } else {
        self.unreadable.insert(file)
      }
      if let workspace, workspace.iconURL == file { workspace.touch() }
    }
    return .making
  }

  var isMaking: Bool { !making.isEmpty }

  /// Waits for the small copies being made.
  func finishMaking() async {
    while let task = making.values.first { await task.value }
  }

  /// A picture another Mac sent, saved as `workspace`'s icon file. It's checked before anything is written: its length,
  /// its format, its pixels, and that it decodes.
  func receive(_ text: String, for workspace: Workspace) -> Received {
    guard text.utf8.count <= (Self.maxBytes + 2) / 3 * 4, let data = Data(base64Encoded: text), data.base64EncodedString() == text,
          let type = Self.pictureType(data) else { return .refused }
    // Named by its contents: the icon cache keeps an image by its address.
    let file = directory.appendingPathComponent("\(workspace.id.uuidString)\(Self.receivedSuffix(data)).\(type)")
    if (try? Data(contentsOf: file)) != data {
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
      } catch {
        return .notSaved
      }
    }
    unreadable.remove(file)
    ready[file] = text
    return .saved(file)
  }

  /// The picked file is gone for good: its small copy goes too.
  public func forget(_ file: URL) {
    ready[file] = nil
    unreadable.remove(file)
    try? FileManager.default.removeItem(at: copyFile(of: file))
  }

  /// `file` is one `receive` saved, `data` still what came: it goes back as it is. A picked file never does, however
  /// small: it may say more than the picture (where a photo was taken).
  private func isReceived(_ file: URL, _ data: Data) -> Bool {
    file.deletingPathExtension().lastPathComponent.hasSuffix(Self.receivedSuffix(data))
  }

  private nonisolated static func receivedSuffix(_ data: Data) -> String { "-\(digest(data))" }

  private func copyFile(of file: URL) -> URL {
    directory.appendingPathComponent("\(Self.digest(Data(file.standardizedFileURL.path.utf8))).sync")
  }

  private nonisolated static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  /// A picture within the limits; nil for any other file, without reading a large one.
  private nonisolated static func read(_ file: URL) -> Data? {
    guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size <= maxBytes,
          let data = try? Data(contentsOf: file), pictureType(data) != nil else { return nil }
    return data
  }

  /// "png" or "jpg" for a whole picture within the limits, nil for anything else. The header's pixels are checked before
  /// anything is decoded.
  nonisolated static func pictureType(_ data: Data) -> String? {
    guard !data.isEmpty, data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let type = ["public.png": "png", "public.jpeg": "jpg"][CGImageSourceGetType(source) as String? ?? ""],
          CGImageSourceGetCount(source) == 1, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
          let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
          (1...maxPixels).contains(width), (1...maxPixels).contains(height),
          IconDecoding.thumbnail(from: data, maxPixelSize: maxPixels) != nil else { return nil }
    return type
  }

  /// `data`'s picture within the limits, drawn at 96 px at most so nothing else of the file goes. As a PNG when that fits;
  /// a picture with nothing see-through as a JPEG then; one with, smaller until its PNG fits (48 px always does).
  nonisolated static func smallCopy(of data: Data) -> Data? {
    for pixels in [maxPixels, 80, 64, 48] {
      guard let image = IconDecoding.image(from: data, maxPixelSize: pixels)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let (drawn, isOpaque) = redrawn(image) else { return nil }
      if let png = encoded(drawn, as: "public.png"), png.count <= maxBytes { return png }
      guard isOpaque else { continue }
      for quality in [0.9, 0.75, 0.5] {
        if let jpeg = encoded(drawn, as: "public.jpeg", quality: quality), jpeg.count <= maxBytes { return jpeg }
      }
    }
    return nil
  }

  /// `image` in plain sRGB with nothing else of the file's (its color profile, where a photo was taken), and whether
  /// every pixel is opaque: a screenshot has an alpha channel with nothing see-through in it.
  private nonisolated static func redrawn(_ image: CGImage) -> (CGImage, isOpaque: Bool)? {
    guard image.width > 0, image.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self), let drawn = context.makeImage() else { return nil }
    let isOpaque = (0..<image.width * image.height).allSatisfy { pixels[$0 * 4 + 3] == 255 }
    return (drawn, isOpaque)
  }

  private nonisolated static func encoded(_ image: CGImage, as type: String, quality: Double? = nil) -> Data? {
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
    let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
    CGImageDestinationAddImage(destination, image, options)
    return CGImageDestinationFinalize(destination) ? out as Data : nil
  }
}
