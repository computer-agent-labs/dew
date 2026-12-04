import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DewCore

/// The person's screenshots and recordings on a report: what a cleaned copy loses (location, camera, maker) and keeps
/// (the pixels, the frames), the limits, and how the store uploads them before the report or reply names them.
@MainActor
final class ReportMediaTests: XCTestCase {
  /// The person's files; `out`, the sheet's own folder the cleaned copies go to.
  private var folder: URL!
  private var out: URL!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReportMediaTests-\(UUID().uuidString)", isDirectory: true)
    out = folder.appendingPathComponent("out", isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
  }

  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  // MARK: Cleaning

  /// A 40 × 30 picture with a location, a camera and its maker, as a phone writes them.
  private func photo(_ name: String, type: UTType) throws -> URL {
    let url = folder.appendingPathComponent(name)
    let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 5, y: 5, width: 10, height: 10))
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = [
      kCGImagePropertyOrientation: 6,
      kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 37.33, kCGImagePropertyGPSLatitudeRef: "N",
                                      kCGImagePropertyGPSLongitude: 122.03, kCGImagePropertyGPSLongitudeRef: "W"],
      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17 Pro"],
      kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "iPhone back camera", kCGImagePropertyExifDateTimeOriginal: "2026:12:04 10:12:33"],
      kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCByline: "Ada"],
    ]
    CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return url
  }

  private func properties(_ url: URL) throws -> [CFString: Any] {
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
  }

  private func pixels(_ url: URL) throws -> Data {
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    return try XCTUnwrap(image.dataProvider?.data as Data?)
  }

  func testAPictureLosesItsLocationCameraAndMakerAndKeepsHowItDraws() async throws {
    for (name, type) in [("photo.jpg", UTType.jpeg), ("photo.heic", .heic), ("shot.png", .png), ("scan.tiff", .tiff)] {
      let source = try photo(name, type: type)
      XCTAssertNotNil(try properties(source)[kCGImagePropertyGPSDictionary], "\(name): the test's picture has a location")
      let media = try await DewReportMediaPrep.prepare(source, in: out).get()
      let kept = try properties(media.file)
      XCTAssertNil(kept[kCGImagePropertyGPSDictionary], "\(name): no location")
      XCTAssertNil(kept[kCGImagePropertyIPTCDictionary], "\(name): no IPTC")
      let tiff = kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
      XCTAssertNil(tiff[kCGImagePropertyTIFFMake], "\(name): no maker")
      XCTAssertNil(tiff[kCGImagePropertyTIFFModel], "\(name): no camera")
      let exif = kept[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
      XCTAssertNil(exif[kCGImagePropertyExifLensModel], "\(name): no lens")
      XCTAssertNil(exif[kCGImagePropertyExifDateTimeOriginal], "\(name): no time taken")
      XCTAssertEqual(kept[kCGImagePropertyOrientation] as? Int, 6, "\(name): still drawn the right way up")
      XCTAssertEqual(kept[kCGImagePropertyPixelWidth] as? Int, 40)
      XCTAssertEqual(media.kind, .picture)
      XCTAssertEqual(media.contentType, ["photo.jpg": "image/jpeg", "photo.heic": "image/heic", "shot.png": "image/png", "scan.tiff": "image/tiff"][name])
      XCTAssertEqual(media.sha256, DewReportMediaPrep.sha256(of: media.file))
      XCTAssertEqual(media.bytes, try media.file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
      XCTAssertNotNil(media.thumbnail)
      XCTAssertNotEqual(media.file, source, "\(name): a copy goes, never the person's file")
      if type == .png || type == .tiff { XCTAssertEqual(try pixels(media.file), try pixels(source), "\(name): lossless") }
    }
  }

  /// A one-second QuickTime movie of 10 frames, with a location, as an iPhone records one (and in its track too).
  private func movie(_ name: String) async throws -> URL {
    let url = folder.appendingPathComponent(name)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let location = AVMutableMetadataItem()
    location.keySpace = .quickTimeMetadata
    location.key = AVMetadataKey.quickTimeMetadataKeyLocationISO6709 as NSString
    location.value = "+37.3300-122.0300/" as NSString
    let author = AVMutableMetadataItem()
    author.keySpace = .quickTimeMetadata
    author.key = AVMetadataKey.quickTimeMetadataKeyAuthor as NSString
    author.value = "Ada" as NSString
    writer.metadata = [location, author]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
    input.metadata = [location]
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48,
    ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<10 {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
      let pixels = try XCTUnwrap(buffer)
      CVPixelBufferLockBaseAddress(pixels, [])
      memset(CVPixelBufferGetBaseAddress(pixels), Int32(frame * 20), CVPixelBufferGetDataSize(pixels))
      CVPixelBufferUnlockBaseAddress(pixels, [])
      adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: 10, timescale: 10))
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    return url
  }

  /// The movie's metadata keys, and its tracks' (`track:` before them).
  private func metadataKeys(_ url: URL) async throws -> [String] {
    let asset = AVURLAsset(url: url)
    let key = { (item: AVMetadataItem) in (item.key as? String) ?? item.identifier?.rawValue ?? "" }
    var keys: [String] = []
    for format in try await asset.load(.availableMetadataFormats) {
      for item in try await asset.loadMetadata(for: format) { keys.append(key(item)) }
    }
    for track in try await asset.load(.tracks) {
      for format in try await track.load(.availableMetadataFormats) {
        for item in try await track.loadMetadata(for: format) { keys.append("track:" + key(item)) }
      }
    }
    return keys
  }

  func testARecordingLosesItsLocationAndAuthorWithoutBeingReEncoded() async throws {
    let source = try await movie("Screen Recording.mov")
    let before = try await metadataKeys(source)
    XCTAssertTrue(before.contains { $0.hasPrefix("track:") && $0.contains("location") }, "the test's movie has a location in its track: \(before)")
    XCTAssertTrue(before.contains { !$0.hasPrefix("track:") && $0.contains("location") }, "and in the movie: \(before)")
    let media = try await DewReportMediaPrep.prepare(source, in: out).get()
    let after = try await metadataKeys(media.file)
    XCTAssertFalse(after.contains { $0.contains("location") }, "\(after)")
    XCTAssertFalse(after.contains { $0.contains("author") }, "\(after)")
    XCTAssertEqual(media.kind, .recording)
    XCTAssertEqual(media.contentType, "video/quicktime")
    XCTAssertEqual(media.name, "Screen Recording.mov")
    XCTAssertEqual(try XCTUnwrap(media.duration), 1, accuracy: 0.05)
    XCTAssertEqual(media.detail.prefix(4), "0:01")
    XCTAssertNotNil(media.thumbnail, "its first frame")
    // Passthrough: the same frames, as many as before.
    let frames = { (url: URL) async throws -> Int in
      let asset = AVURLAsset(url: url)
      let tracks = try await asset.loadTracks(withMediaType: .video)
      let track = try XCTUnwrap(tracks.first)
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
      reader.add(output)
      reader.startReading()
      var n = 0
      while output.copyNextSampleBuffer() != nil { n += 1 }
      return n
    }
    let framesBefore = try await frames(source), framesAfter = try await frames(media.file)
    XCTAssertEqual(framesAfter, framesBefore)
  }

  func testWhatIsntTakenAndWhy() async throws {
    let words = folder.appendingPathComponent("notes.txt")
    try "hello".write(to: words, atomically: true, encoding: .utf8)
    let notText = await DewReportMediaPrep.prepare(words, in: out).failure
    XCTAssertEqual(notText, .notMedia("notes.txt"))
    // Sound isn't a recording of the screen: refused by its type, not sent as a movie.
    let voice = folder.appendingPathComponent("voice.m4a")
    try Data(repeating: 1, count: 64).write(to: voice)
    let notMovie = await DewReportMediaPrep.prepare(voice, in: out).failure
    XCTAssertEqual(notMovie, .notMedia("voice.m4a"))
    // Over the limit: refused by its size, before it's read (a sparse file, never written out).
    let big = folder.appendingPathComponent("huge.png")
    FileManager.default.createFile(atPath: big.path, contents: nil)
    let handle = try FileHandle(forWritingTo: big)
    try handle.truncate(atOffset: UInt64(DewReportMediaLimits.picture + 1))
    try handle.close()
    let overPicture = await DewReportMediaPrep.prepare(big, in: out).failure
    XCTAssertEqual(overPicture, .tooLarge("huge.png", .picture))
    let long = folder.appendingPathComponent("long.mov")
    FileManager.default.createFile(atPath: long.path, contents: nil)
    let movieHandle = try FileHandle(forWritingTo: long)
    try movieHandle.truncate(atOffset: UInt64(DewReportMediaLimits.recording + 1))
    try movieHandle.close()
    let refused = await DewReportMediaPrep.prepare(long, in: out).failure
    XCTAssertEqual(refused, .tooLarge("long.mov", .recording))
    XCTAssertEqual(refused?.message, "long.mov is over 100 MB. Trim it in QuickTime (Edit › Trim) and add it again.")
    // A picture that isn't one.
    let broken = folder.appendingPathComponent("broken.png")
    try Data("not a png".utf8).write(to: broken)
    let notPNG = await DewReportMediaPrep.prepare(broken, in: out).failure
    XCTAssertEqual(notPNG, .unreadable("broken.png"))

    // 5 at most, 200 MB together.
    let one = { (bytes: Int) in DewReportMedia(kind: .recording, name: "r.mov", contentType: "video/quicktime", file: big, bytes: bytes, sha256: "") }
    XCTAssertNil(DewReportMediaLimits.refusal(adding: one(10), to: Array(repeating: one(10), count: 4)))
    XCTAssertEqual(DewReportMediaLimits.refusal(adding: one(10), to: Array(repeating: one(10), count: 5)), .tooMany)
    XCTAssertEqual(DewReportMediaLimits.refusal(adding: one(1), to: [one(100 << 20), one(100 << 20)]), .tooMuchTogether)
  }

  // MARK: Sending

  final class FakeUploader: DewReportFileUploading, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(file: URL, type: String, url: URL)] = []
    var calls: [(file: URL, type: String, url: URL)] { lock.withLock { _calls } }
    func upload(_ file: URL, contentType: String, to url: URL, sent: @escaping @Sendable (Int64) -> Void) async throws -> String {
      let n = lock.withLock { () -> Int in
        _calls.append((file, contentType, url))
        return _calls.count
      }
      sent(5)
      return "kg_\(n)"
    }
  }

  private func makeStore(_ transport: FakeDewTransport, uploader: FakeUploader) -> ReportsStore {
    let api = DewAPIClient(config: DewTestConfig.config, transport: transport)
    let store = ReportsStore(api: api, token: { "dew_t" }, accountID: { "u_1" }, defaults: UserDefaults(suiteName: "ReportMediaTests-\(UUID().uuidString)")!)
    store.fileUploader = uploader
    return store
  }

  private func grant(_ id: String = "up_1", url: String = "https://storage.example.test/api/storage/upload?token=t") -> FakeDewTransport.Response {
    .json(["upload": ["id": id, "url": url, "expiresAt": Date().timeIntervalSince1970 * 1000 + 3_600_000]], status: 201)
  }

  private func ready(_ name: String = "shot.png") async throws -> DewReportMedia {
    try await DewReportMediaPrep.prepare(try photo(name, type: .png), in: out).get()
  }

  private let submission = DewReportSubmission(kind: .problem, text: "Pages go blank", app: .init(version: "0.0.40", build: 41), mac: .init(model: "Mac", macOS: "26.1"))

  func testEachFileGoesToItsUploadURLThenTheReportNamesIt() async throws {
    let transport = FakeDewTransport()
    transport.set("POST", "/v1/tickets/uploads", grant())
    transport.set("POST", "/v1/tickets", .json(["ticket": ReportsTests.reportJSON(number: 7)], status: 201))
    let uploader = FakeUploader()
    let store = makeStore(transport, uploader: uploader)
    let picture = try await ready()
    final class Seen { var fractions: [Double] = [] }
    let progress = Seen()
    _ = try await store.send(submission, media: [picture]) { progress.fractions.append($0) }
    let asked = try XCTUnwrap(transport.requests("POST", "/v1/tickets/uploads").first?.jsonBody)
    XCTAssertEqual(asked["name"] as? String, "shot.png")
    XCTAssertEqual(asked["contentType"] as? String, "image/png")
    XCTAssertEqual(asked["bytes"] as? Int, picture.bytes)
    XCTAssertEqual(asked["sha256"] as? String, picture.sha256)
    XCTAssertEqual(uploader.calls.map(\.file), [picture.file], "the cleaned copy goes")
    XCTAssertEqual(uploader.calls.map(\.type), ["image/png"])
    let body = try XCTUnwrap(transport.requests("POST", "/v1/tickets").first?.jsonBody)
    XCTAssertEqual(body["media"] as? [[String: String]], [["upload": "up_1", "storageId": "kg_1"]])
    XCTAssertEqual(progress.fractions.last, 1)
    // Without pictures the body is as before (no `media`).
    _ = try await store.send(submission)
    XCTAssertNil(transport.requests("POST", "/v1/tickets").last?.jsonBody?["media"])
  }

  func testAnUploadURLIsHTTPSOrTheAPIsOwnOrigin() {
    let api = DewAPIClient(config: DewTestConfig.config, transport: FakeDewTransport())
    XCTAssertNotNil(api.reportUploadURL("https://example-123.convex.cloud/api/storage/upload?token=x"))
    XCTAssertNil(api.reportUploadURL("http://storage.example.test/upload"))
    XCTAssertNil(api.reportUploadURL("file:///etc/passwd"))
    let mock = DewAPIClient(config: DewBackendConfig(apiBase: URL(string: "http://127.0.0.1:5123/mock-api")!, appVersion: "0", deviceID: "d",
                                                     deviceName: "Mac"), transport: FakeDewTransport())
    XCTAssertNotNil(mock.reportUploadURL("http://127.0.0.1:5123/mock-api/__mock/upload/up_1"))
    XCTAssertNil(mock.reportUploadURL("http://127.0.0.1:9999/mock-api/__mock/upload/up_1"))
    XCTAssertNil(mock.reportUploadURL("http://example.test:5123/upload"))
  }

  func testTryAgainReusesWhatWentAndAGoneUploadIsSentAgainOnce() async throws {
    let transport = FakeDewTransport()
    transport.set("POST", "/v1/tickets/uploads", grant())
    transport.set("POST", "/v1/tickets", .json(["error": ["code": "internal", "message": "x"]], status: 500))
    let uploader = FakeUploader()
    let store = makeStore(transport, uploader: uploader)
    let picture = try await ready()
    do { _ = try await store.send(submission, media: [picture]); XCTFail("sent") } catch {}
    // Try again: the file isn't sent again.
    transport.set("POST", "/v1/tickets", .json(["ticket": ReportsTests.reportJSON(number: 7)], status: 201))
    _ = try await store.send(submission, media: [picture])
    XCTAssertEqual(uploader.calls.count, 1)
    XCTAssertEqual(transport.requests("POST", "/v1/tickets/uploads").count, 1)

    // The server says an upload is gone (410): everything goes again, once, then the error shows.
    transport.set("POST", "/v1/tickets", .json(["error": ["code": "upload_gone", "message": "Add it again."]], status: 410))
    let other = try await ready("other.png")
    do {
      _ = try await store.send(submission, media: [other])
      XCTFail("sent")
    } catch DewAPIError.http(let status, _) {
      XCTAssertEqual(status, 410)
    }
    XCTAssertEqual(uploader.calls.count, 3, "uploaded, then once more")
    XCTAssertEqual(transport.requests("POST", "/v1/tickets").count, 4)
  }

  func testAReplyCanBePicturesAlone() async throws {
    let transport = FakeDewTransport()
    transport.set("POST", "/v1/tickets/uploads", grant())
    let thread: [String: Any] = ["ticket": ReportsTests.reportJSON(number: 7), "messages": [
      ["author": "person", "text": "", "at": 2_000.0, "files": [["kind": "picture", "name": "shot.png", "bytes": 10]]],
    ]]
    transport.set("POST", "/v1/tickets/DEW-0007/messages", .json(thread))
    let store = makeStore(transport, uploader: FakeUploader())
    let answer = try await store.reply("DEW-0007", text: "", media: [try await ready()])
    let body = try XCTUnwrap(transport.requests("POST", "/v1/tickets/DEW-0007/messages").first?.jsonBody)
    XCTAssertEqual(body["text"] as? String, "")
    XCTAssertEqual(body["media"] as? [[String: String]], [["upload": "up_1", "storageId": "kg_1"]])
    XCTAssertEqual(answer.messages.first?.files, [DewReport.Attachment(kind: "picture", name: "shot.png", bytes: 10)])
    // A reply's file on the report, and a thread from a server before pictures.
    var json = ReportsTests.reportJSON(number: 7)
    json["attachments"] = [["kind": "recording", "name": "r.mov", "bytes": 5, "reply": true], ["kind": "crash", "name": "Dew.ips", "bytes": 3]]
    let report = try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(report.attachments.map(\.reply), [true, false])
    XCTAssertEqual(report.attachments.map(\.isMedia), [true, false])
    let old = try JSONDecoder().decode(DewReportMessage.self, from: Data(#"{"author":"dew","text":"Which site?","at":1}"#.utf8))
    XCTAssertEqual(old.files, [])
  }
}

private extension Result {
  var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}
