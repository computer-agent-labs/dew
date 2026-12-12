import Foundation

/// Reads the bookmarks file every browser exports (the Netscape bookmark file: `<!DOCTYPE NETSCAPE-Bookmark-file-1>`,
/// folders as `<DT><H3>` followed by a `<DL>`, pages as `<DT><A HREF>`), for the import sheet's Bookmarks file row.
///
/// The tags are never closed the XML way (`<DT>`, `<p>`), so it reads them as a stream: an `<H3>` names the folder the
/// next `<DL>` opens, a `</DL>` closes it, an `<A>` is a page in the folder that's open. Where the top level lands
/// (`ImportedBookmarks`):
/// - the folder marked `PERSONAL_TOOLBAR_FOLDER` (Chrome's bookmarks bar, Firefox's toolbar): the bar;
/// - the folder marked `UNFILED_BOOKMARKS_FOLDER` (Firefox's other bookmarks): its contents go with the rest;
/// - a folder with `id="com.apple.ReadingList"`: the reading list;
/// - everything else (Chrome writes its other and mobile bookmarks loose at the top; Firefox its menu): the rest.
/// Descriptions (`<DD>`), separators (`<HR>`) and icons are left out. Files are UTF-8, else read as Windows Latin 1.
/// A bookmarks file declares itself (`<!DOCTYPE NETSCAPE-Bookmark-file-1>`, which every browser writes); one without
/// it counts only when its list holds a page or folder the way exports write them (`<DT>` then `<A>` or `<H3>`), so a
/// saved web page with a definition list (`<DL>`, `<DT>` then words) isn't read as bookmarks.
public enum BookmarksHTMLReader {
  public enum ReadError: Error, Equatable {
    /// Not a bookmarks file: no Netscape doctype, and no list of pages written as exports write them.
    case notABookmarksFile
  }

  /// More than this isn't read (an export with every page's icon inline is a few MB).
  public static let maxBytes = 64 * 1024 * 1024
  /// Folders nested deeper than this give their pages to the one above (Shelves keep fewer levels anyway).
  static let maxDepth = 32

  /// The bookmarks in `data`. An empty file, or a bookmarks file with none, reads as no bookmarks; anything else
  /// throws `notABookmarksFile`.
  public static func read(_ data: Data) throws(ReadError) -> ImportedBookmarks {
    guard data.count <= maxBytes else { throw .notABookmarksFile }
    let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? ""
    return try read(text)
  }

  public static func read(_ text: String) throws(ReadError) -> ImportedBookmarks {
    if text.allSatisfy(\.isWhitespace) { return ImportedBookmarks(bar: [], other: []) }
    var scanner = TagScanner(Array(text.utf8))
    var declared = false

    /// A folder being read: its title and marks, and what's in it so far. The first is the file's own list.
    var stack: [Folder] = [Folder(title: "", attributes: [:])]
    // The folder an `<H3>` named, waiting for its `<DL>`.
    var named: (title: String, attributes: [String: String])?
    // `<DL>`s opened past `maxDepth`: their pages stay in the folder above.
    var flattened = 0
    var sawList = false
    // A `<DT>` whose next tag is an `<A>` or an `<H3>`: an entry as exports write it (a definition list's `<DT>` holds words).
    var afterTerm = false
    var sawEntry = false

    func add(_ node: Node) { stack[stack.count - 1].children.append(node) }

    while let tag = scanner.nextTag() {
      if afterTerm, tag.name == "a" || tag.name == "h3" { sawEntry = true }
      afterTerm = tag.name == "dt"
      switch tag.name {
      case "!doctype":
        declared = declared || tag.raw.lowercased().contains("netscape-bookmark-file")
      case "h3":
        named = (scanner.text(closing: "h3"), tag.attributes)
      case "dl":
        // The file's own outermost list is the root already there.
        if !sawList, named == nil, stack.count == 1, stack[0].children.isEmpty {
          sawList = true
          continue
        }
        sawList = true
        if stack.count > maxDepth {
          flattened += 1
        } else {
          let folder = named ?? ("", [:])
          stack.append(Folder(title: folder.title, attributes: folder.attributes))
        }
        named = nil
      case "/dl":
        if flattened > 0 {
          flattened -= 1
        } else if stack.count > 1, let folder = stack.popLast() {
          // A list with no `<H3>` of its own adds its pages to the folder it's in.
          if folder.title.isEmpty, folder.attributes.isEmpty { stack[stack.count - 1].children += folder.children } else { add(.folder(folder)) }
        }
      case "a":
        let title = scanner.text(closing: "a")
        // An empty folder's `<H3>` may have no `<DL>` after it.
        named = nil
        guard let href = tag.attributes["href"]?.trimmingCharacters(in: .whitespacesAndNewlines), !href.isEmpty else { continue }
        add(.page(title: title, url: href, added: date(tag.attributes["add_date"])))
      default:
        break
      }
    }
    while stack.count > 1, let folder = stack.popLast() { stack[stack.count - 1].children.append(.folder(folder)) }

    guard declared || (sawList && sawEntry) else { throw .notABookmarksFile }
    return sorted(stack[0].children)
  }

  /// The top level sorted into the bar, the reading list and the rest.
  static func sorted(_ top: [Node]) -> ImportedBookmarks {
    var bar: [ImportedBookmarkNode] = []
    var other: [ImportedBookmarkNode] = []
    var readingList: [ImportedBookmarkNode] = []
    for node in top {
      guard case let .folder(folder) = node else {
        other.append(node.imported)
        continue
      }
      let marks = folder.attributes
      if marks["personal_toolbar_folder"]?.lowercased() == "true" {
        bar += folder.children.map(\.imported)
      } else if marks["unfiled_bookmarks_folder"]?.lowercased() == "true" {
        other += folder.children.map(\.imported)
      } else if marks["id"] == "com.apple.ReadingList" {
        readingList += node.imported.flattened().map { .bookmark(title: $0.bookmark.title, url: $0.bookmark.url, added: $0.bookmark.added) }
      } else {
        other.append(node.imported)
      }
    }
    return ImportedBookmarks(bar: bar, other: other, readingList: readingList)
  }

  /// `ADD_DATE` in seconds since 1970 (Chrome, Firefox); milliseconds or microseconds when it's that big. One that
  /// can't be a real date (before 1990, in the future, not a finite number) is none, as the other readers' dates are
  /// (`BrowserImportApplier.isPlausibleVisitDate`): Shelves keep it, and exporting them again writes it as a whole number.
  static func date(_ value: String?, now: Date = Date()) -> Date? {
    guard let value, let number = Double(value.trimmingCharacters(in: .whitespaces)), number.isFinite, number > 0 else { return nil }
    let seconds = number > 1e14 ? number / 1e6 : number > 1e11 ? number / 1e3 : number
    let date = Date(timeIntervalSince1970: seconds)
    return BrowserImportApplier.isPlausibleVisitDate(date, now: now) ? date : nil
  }

  struct Folder {
    var title: String
    var attributes: [String: String]
    var children: [Node] = []
  }

  indirect enum Node {
    case folder(Folder)
    case page(title: String, url: String, added: Date?)

    var imported: ImportedBookmarkNode {
      switch self {
      case let .folder(folder): return .folder(title: folder.title, children: folder.children.map(\.imported))
      case let .page(title, url, added): return .bookmark(title: title, url: url, added: added)
      }
    }
  }
}

/// The tags of an HTML file in order, with their attributes (names lowercased, values with entities decoded), and the
/// text up to a closing tag. Comments are skipped; quotes in attribute values may hold `>`.
struct TagScanner {
  struct Tag {
    /// Lowercased, with a leading "/" for a closing tag ("/dl") and "!doctype" for the doctype.
    var name: String
    var attributes: [String: String]
    /// Everything between `<` and `>`.
    var raw: String
  }

  private let bytes: [UInt8]
  private var index = 0

  init(_ bytes: [UInt8]) { self.bytes = bytes }

  private static let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">")

  mutating func nextTag() -> Tag? {
    while index < bytes.count {
      guard bytes[index] == Self.lt else {
        index += 1
        continue
      }
      // A comment runs to "-->".
      if starts(with: "<!--", at: index) {
        index = find("-->", from: index + 4).map { $0 + 3 } ?? bytes.count
        continue
      }
      let start = index + 1
      var end = start
      var quote: UInt8?
      while end < bytes.count {
        let byte = bytes[end]
        if let open = quote {
          if byte == open { quote = nil }
        } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
          quote = byte
        } else if byte == Self.gt {
          break
        }
        end += 1
      }
      index = min(end + 1, bytes.count)
      let raw = String(decoding: bytes[start..<min(end, bytes.count)], as: UTF8.self)
      guard let tag = Self.parse(raw) else { continue }
      return tag
    }
    return nil
  }

  /// The text from here to the next tag (exports write a title's `<` as `&lt;`), entities decoded and spaces collapsed.
  /// The scanner goes past `</name>` (case aside) when it's that next tag, else stops before the tag: a title left
  /// unclosed takes nothing after it.
  mutating func text(closing name: String) -> String {
    let start = index
    let end = bytes[start...].firstIndex(of: Self.lt) ?? bytes.count
    index = end
    if isClosing(name, at: end), let close = find(">", from: end) { index = close + 1 }
    let text = Self.decodeEntities(String(decoding: bytes[start..<end], as: UTF8.self))
    return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  static func parse(_ raw: String) -> Tag? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = trimmed.first, first.isLetter || first == "/" || first == "!" else { return nil }
    let closing = first == "/"
    let body = closing ? trimmed.dropFirst() : trimmed[...]
    let word = body.prefix { !$0.isWhitespace && $0 != "/" }
    guard !word.isEmpty else { return nil }
    return Tag(name: (closing ? "/" : "") + word.lowercased(), attributes: attributes(body.dropFirst(word.count)), raw: raw)
  }

  /// `NAME="value"`, `NAME='value'`, `NAME=value` and a bare `NAME` (as "").
  static func attributes(_ text: Substring) -> [String: String] {
    var result: [String: String] = [:]
    var i = text.startIndex
    func skipSpace() { while i < text.endIndex, text[i].isWhitespace || text[i] == "/" { i = text.index(after: i) } }
    while true {
      skipSpace()
      guard i < text.endIndex else { break }
      let nameStart = i
      while i < text.endIndex, !text[i].isWhitespace, text[i] != "=", text[i] != "/" { i = text.index(after: i) }
      let name = text[nameStart..<i].lowercased()
      while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
      var value = ""
      if i < text.endIndex, text[i] == "=" {
        i = text.index(after: i)
        while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
        if i < text.endIndex, text[i] == "\"" || text[i] == "'" {
          let quote = text[i]
          let valueStart = text.index(after: i)
          let valueEnd = text[valueStart...].firstIndex(of: quote) ?? text.endIndex
          value = String(text[valueStart..<valueEnd])
          i = valueEnd < text.endIndex ? text.index(after: valueEnd) : valueEnd
        } else {
          let valueStart = i
          while i < text.endIndex, !text[i].isWhitespace { i = text.index(after: i) }
          value = String(text[valueStart..<i])
        }
      }
      if !name.isEmpty, result[name] == nil { result[name] = decodeEntities(value) }
    }
    return result
  }

  /// `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&nbsp;`, `&#39;` and `&#x27;`; anything else stays as written.
  static func decodeEntities(_ text: String) -> String {
    guard text.contains("&") else { return text }
    var result = ""
    var rest = Substring(text)
    while let amp = rest.firstIndex(of: "&") {
      result += rest[..<amp]
      let after = rest[rest.index(after: amp)...]
      guard let semi = after.prefix(10).firstIndex(of: ";") else {
        result += "&"
        rest = after
        continue
      }
      let entity = after[..<semi]
      let decoded: String? = switch entity.lowercased() {
      case "amp": "&"
      case "lt": "<"
      case "gt": ">"
      case "quot": "\""
      case "apos": "'"
      case "nbsp": " "
      default:
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
          UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        } else if entity.hasPrefix("#") {
          UInt32(entity.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        } else {
          nil
        }
      }
      if let decoded {
        result += decoded
        rest = after[after.index(after: semi)...]
      } else {
        result += "&"
        rest = after
      }
    }
    return result + rest
  }

  private func starts(with ascii: String, at position: Int) -> Bool {
    let needle = Array(ascii.utf8)
    guard position + needle.count <= bytes.count else { return false }
    return Array(bytes[position..<position + needle.count]) == needle
  }

  private func find(_ ascii: String, from position: Int) -> Int? {
    let needle = Array(ascii.utf8)
    guard !needle.isEmpty, position < bytes.count else { return nil }
    var i = position
    while i + needle.count <= bytes.count {
      if bytes[i] == needle[0], Array(bytes[i..<i + needle.count]) == needle { return i }
      i += 1
    }
    return nil
  }

  /// Whether `</name>` (case aside, spaces before the `>` allowed) starts at `position`.
  private func isClosing(_ name: String, at position: Int) -> Bool {
    let needle = Array("</\(name)".utf8)
    guard position + needle.count <= bytes.count, bytes[position] == Self.lt, bytes[position + 1] == UInt8(ascii: "/") else { return false }
    for k in 2..<needle.count where bytes[position + k] | 0x20 != needle[k] { return false }
    let next = position + needle.count
    return next >= bytes.count || bytes[next] == Self.gt || bytes[next] == UInt8(ascii: " ")
  }
}
