import Darwin
import Foundation

/// A file a `dew` command's step brought down: which running step a download is from, and what the command's answer says
/// of it. A step that opens or clicks an address that turns out to be a file has no page to wait for (`DewSettle`).
public enum StepDownloads {
  /// A command running now that may bring a file down: the run it's part of, the pages it has acted on, and the pages
  /// that were open when it began.
  /// `acts`: it did something on its pages (a `wait` only watches).
  public struct Step: Equatable, Sendable {
    public var run: String?
    public var pages: Set<UUID>
    public var openBefore: Set<UUID>
    public var acts: Bool
    public init(run: String?, pages: Set<UUID>, openBefore: Set<UUID> = [], acts: Bool = true) {
      self.run = run; self.pages = pages; self.openBefore = openBefore; self.acts = acts
    }
  }

  /// The step (its place in `steps`, oldest first) that brought down a file from `page`: one acting on that page, or on
  /// the page that opened it during the step. None when the person was acting on it themselves, or when steps of two runs
  /// are: a file nobody can say is an agent's stays the person's. So does one that comes while a step only waits on a
  /// page of the person's (not `agentsPage`): a menu or a key of theirs, or a slow click, brings one that way too.
  public static func step(for page: UUID, opener: UUID?, agentsPage: Bool, personActs: Bool, among steps: [Step]) -> Int? {
    guard !personActs else { return nil }
    let found = steps.indices.filter { i in
      guard agentsPage || steps[i].acts else { return false }
      return steps[i].pages.contains(page) || (opener.map(steps[i].pages.contains) == true && !steps[i].openBefore.contains(page))
    }
    // A step inside another (a batch's) is of the same run: the inner one's answer says it.
    guard let last = found.last, found.allSatisfy({ steps[$0].run == steps[last].run }) else { return nil }
    return last
  }

  /// What a command's answer says of one file.
  public struct Report: Equatable, Sendable {
    public var id: Int
    public var name: String
    public var mimeType: String
    public var received: Int64
    /// -1 when the site didn't say.
    public var total: Int64
    public var state: DownloadState
    public var flagged: Bool

    public init(id: Int, name: String, mimeType: String, received: Int64, total: Int64, state: DownloadState, flagged: Bool) {
      self.id = id; self.name = name; self.mimeType = mimeType; self.received = received; self.total = total
      self.state = state; self.flagged = flagged
    }

    /// Whether there's nothing more to wait for: it's here, it failed, or it waits for the person.
    public var isOver: Bool {
      if flagged { return true }
      switch state {
      case .completed, .cancelled, .failed, .paused: return true
      case .inProgress: return false
      }
    }

    /// The type as the site gave it, or the name's ending when it only said "a file".
    var type: String {
      let given = mimeType.lowercased()
      if !given.isEmpty, given != "application/octet-stream", given != "binary/octet-stream" { return StepDownloads.line(given, limit: 80) }
      let ending = (name as NSString).pathExtension
      return ending.isEmpty ? "unknown type" : "." + StepDownloads.line(ending.lowercased(), limit: 16)
    }

    public var text: String {
      let file = "\"\(StepDownloads.line(name, limit: 120))\""
      if flagged, state == .inProgress || state == .paused {
        return "a file is held: Dew's safety check flagged \(file) (\(type)), download \(id), and only the person can keep it"
      }
      switch state {
      case .completed: return "a file came down: \(file) (\(type), \(StepDownloads.size(max(received, 0)))), download \(id)"
      case .inProgress, .paused:
        let of = total > 0 ? " of \(StepDownloads.size(total))" : ""
        return "a file is \(state == .paused ? "paused" : "still coming down"): \(file) (\(type), \(StepDownloads.size(max(received, 0)))\(of) so far), download \(id)"
      case .cancelled: return "a file didn't come down: \(file) (\(type)), download \(id), was canceled"
      case .failed: return "a file didn't come down: \(file) (\(type)), download \(id), failed"
      }
    }

    public var data: [String: Any] {
      let said: String = switch state {
      case _ where flagged && !(state == .completed): "held"
      case .completed: "completed"
      case .inProgress: "inProgress"
      case .paused: "paused"
      case .cancelled: "canceled"
      case .failed: "failed"
      }
      return ["id": id, "name": StepDownloads.line(name, limit: 120), "type": type, "bytes": received, "state": said]
    }
  }

  /// A site's own words (a file's name) on one line: no line breaks, hidden or control characters, or quotation marks that
  /// would end the quote it stands in. A long one loses its middle, so its ending shows.
  static func line(_ text: String, limit: Int) -> String {
    let hidden = CharacterSet.controlCharacters.union(.newlines).union(.illegalCharacters)
    let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter { !hidden.contains($0) })).replacingOccurrences(of: "\"", with: "'")
    guard clean.count > limit else { return clean }
    return "\(clean.prefix(limit - limit / 3 - 1))…\(clean.suffix(limit / 3))"
  }

  static func size(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: "en_US")))
  }
}

/// Which file a download was when it finished, by the file itself: the same after a rename, another once something else
/// is in its place or it was written to.
public struct FileStamp: Equatable, Sendable {
  public var device: Int32
  public var inode: UInt64
  public var size: Int64
  public var modified: TimeInterval

  /// The regular file at `url` (a link isn't one).
  public init?(_ url: URL) {
    var info = stat()
    guard url.isFileURL, lstat(url.path, &info) == 0 else { return nil }
    self.init(info)
  }

  /// The regular file `descriptor` is open on.
  public init?(descriptor: Int32) {
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { return nil }
    self.init(info)
  }

  private init?(_ info: stat) {
    guard info.st_mode & S_IFMT == S_IFREG else { return nil }
    device = info.st_dev; inode = info.st_ino; size = info.st_size
    modified = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
  }
}
