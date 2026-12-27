#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CryptoKit
import DewCore
import DewEngine
import GRDB

// The import's fixtures, shared by the command bar's suites (CommandTrackSuites.swift) and the setup suites
// (SetupFlowTests, DewSetupDewAgentTests): a fake Chrome home and a scripted Keychain. Their own file, so the suites the
// app runs (Set up with Dew) build without the command bar's suites, which wait for its surface there.

/// A fake home with a Chrome profile ("Personal"): 2 visited pages, a bookmarks bar (Mail, Work/Tracker) + other
/// bookmark, a session with one window, one Web Store extension.
enum FixtureChromeHome {
  static let safeStoragePassword = "e2e-fixture-safe-storage"
  static let extensionID = "aaaabbbbccccddddeeeeffffgggghhhh"

  static func addWorkProfile(to chrome: URL, bookmarkPath: String = "") throws {
    // A second profile, "Work", with two bookmarks of its own.
    let work = chrome.appendingPathComponent("Profile 1")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["roots": [
      "bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
        ["type": "url", "name": "Work wiki", "url": "https://wiki.work-e2e.example.com/\(bookmarkPath)"],
        ["type": "url", "name": "Work board", "url": "https://board.work-e2e.example.com/\(bookmarkPath)"],
      ]],
    ]]).write(to: work.appendingPathComponent("Bookmarks"))
    try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Default": ["name": "Personal"], "Profile 1": ["name": "Work"]],
                                                            "profiles_order": ["Default", "Profile 1"]]])
      .write(to: chrome.appendingPathComponent("Local State"))
  }

  static func make(withSecrets: Bool = false, bookmarkPath: String = "") throws -> URL {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("dew-e2e-import-\(UUID().uuidString)")
    let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
    let profile = chrome.appendingPathComponent("Default")
    try fm.createDirectory(at: profile.appendingPathComponent("Sessions"), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Default": ["name": "Personal"]]]])
      .write(to: chrome.appendingPathComponent("Local State"))

    // History
    let base = Int64((Date().addingTimeInterval(-3600).timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
    let sql = """
      CREATE TABLE urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR);
      CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL);
      INSERT INTO urls VALUES (1, 'https://e2e-import.example.com/', 'E2E Import Home'), (2, 'https://e2e-import.example.com/docs', 'E2E Import Docs');
      INSERT INTO visits VALUES (1, 1, \(base)), (2, 1, \(base + 60_000_000)), (3, 2, \(base + 120_000_000));
      """
    try Self.writeSQLite(profile.appendingPathComponent("History"), sql)

    // Bookmarks
    let bookmarks: [String: Any] = ["roots": [
      "bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
        ["type": "url", "name": "Mail", "url": "https://mail.example.com/\(bookmarkPath)"],
        ["type": "folder", "name": "Work", "children": [["type": "url", "name": "Tracker", "url": "https://tracker.example.com/\(bookmarkPath)"]]],
      ]],
      "other": ["type": "folder", "name": "Other", "children": [["type": "url", "name": "Recipes", "url": "https://recipes.example.com/\(bookmarkPath)"]]],
      "synced": ["type": "folder", "name": "Mobile", "children": [] as [Any]],
    ]]
    try JSONSerialization.data(withJSONObject: bookmarks).write(to: profile.appendingPathComponent("Bookmarks"))

    // Session: one window, two tabs.
    func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
    func pad(_ b: [UInt8]) -> [UInt8] { b + [UInt8](repeating: 0, count: (4 - b.count % 4) % 4) }
    func navigation(tab: UInt32, url: String, title: String) -> [UInt8] {
      let body = le32(tab) + le32(0) + pad(le32(UInt32(url.utf8.count)) + Array(url.utf8))
        + pad(le32(UInt32(title.utf16.count)) + title.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) + le32(0)
      return le32(UInt32(body.count)) + body
    }
    var snss = Array("SNSS".utf8) + le32(3)
    for (id, payload) in [(UInt8(0), le32(1) + le32(10)), (0, le32(1) + le32(11)),
                          (6, navigation(tab: 10, url: "https://open-tab-1.example.com/", title: "Open 1")),
                          (6, navigation(tab: 11, url: "https://open-tab-2.example.com/", title: "Open 2"))] {
      let size = UInt16(payload.count + 1)
      snss += [UInt8(size & 0xFF), UInt8(size >> 8), id] + payload
    }
    try Data(snss).write(to: profile.appendingPathComponent("Sessions/Session_13400000000000000"))

    // Favicons: Mail and the first open tab have icons of their own, Tracker only its site's (another of its pages).
    try writeSQLite(profile.appendingPathComponent("Favicons"), """
      CREATE TABLE favicons(id INTEGER PRIMARY KEY, url LONGVARCHAR NOT NULL, icon_type INTEGER DEFAULT 1);
      CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL, last_updated INTEGER DEFAULT 0,
        image_data BLOB, width INTEGER DEFAULT 0, height INTEGER DEFAULT 0, last_requested INTEGER DEFAULT 0);
      CREATE TABLE icon_mapping(id INTEGER PRIMARY KEY, page_url LONGVARCHAR NOT NULL, icon_id INTEGER);
      """)
    let favicons = try DatabaseQueue(path: profile.appendingPathComponent("Favicons").path)
    try favicons.write { db in
      for (id, page, icon, color, letter) in [(1, "https://mail.example.com/", "https://mail.example.com/mail.png", NSColor.systemBlue, "M"),
                                              (2, "https://tracker.example.com/board/7", "https://tracker.example.com/t.png", NSColor.systemGreen, "T"),
                                              (3, "https://open-tab-1.example.com/", "https://open-tab-1.example.com/1.png", NSColor.systemPink, "1")] {
        try db.execute(sql: "INSERT INTO favicons(id, url, icon_type) VALUES (?, ?, 1)", arguments: [id, icon])
        try db.execute(sql: "INSERT INTO icon_mapping(page_url, icon_id) VALUES (?, ?)", arguments: [page, id])
        try db.execute(sql: "INSERT INTO favicon_bitmaps(icon_id, image_data, width, height) VALUES (?, ?, 32, 32)",
                       arguments: [id, iconPNG(color, letter)])
      }
    }
    try favicons.close()

    // Extension
    let ext = profile.appendingPathComponent("Extensions/aaaabbbbccccddddeeeeffffgggghhhh/1.0_0")
    try fm.createDirectory(at: ext, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["name": "Fixture Helper", "version": "1.0"]).write(to: ext.appendingPathComponent("manifest.json"))
    if withSecrets { try addSecrets(profile: profile) }
    return home
  }

  /// An extension the browser loads from a folder ("Load unpacked"): the folder under `home` (`Developer/<name>`, a
  /// manifest asking for storage and every example.com site), and Chrome's entry for it in the profile's `Preferences`
  /// (location 4, its path, the id Chrome gives that path). Returns its id and folder.
  @discardableResult
  static func addUnpacked(home: URL, profile: URL, name: String, enabled: Bool = true, icon: NSColor? = nil) throws -> (id: String, folder: URL) {
    let fm = FileManager.default
    let folder = home.appendingPathComponent("Developer/\(name.replacingOccurrences(of: " ", with: "-").lowercased())", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    var manifest: [String: Any] = ["manifest_version": 3, "name": name, "version": "0.1", "permissions": ["storage"],
                                   "host_permissions": ["https://*.example.com/*"]]
    if let icon {
      // A rounded square of `icon` with the name's first letter, as its 128-pixel icon.
      let image = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
        icon.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 28, yRadius: 28).fill()
        let letter = NSAttributedString(string: String(name.prefix(1)), attributes: [
          .font: NSFont.systemFont(ofSize: 72, weight: .bold), .foregroundColor: NSColor.white])
        let size = letter.size()
        letter.draw(at: NSPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2))
        return true
      }
      if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try png.write(to: folder.appendingPathComponent("icon128.png"))
        manifest["icons"] = ["128": "icon128.png"]
      }
    }
    try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
    // Chrome keeps the path with symlinks resolved (/private/var/…), and its id comes from that.
    guard let resolved = realpath(folder.path, nil) else { throw CocoaError(.fileNoSuchFile) }
    let real = String(cString: resolved)
    free(resolved)
    let id = unpackedExtensionID(forPath: real)
    let preferences = profile.appendingPathComponent("Preferences")
    var json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: preferences))) as? [String: Any] ?? [:]
    var extensions = json["extensions"] as? [String: Any] ?? [:]
    var settings = extensions["settings"] as? [String: Any] ?? [:]
    settings[id] = ["location": 4, "path": real, "creation_flags": 38, "from_webstore": false,
                    "disable_reasons": enabled ? [] : [1]] as [String: Any]
    extensions["settings"] = settings
    json["extensions"] = extensions
    try JSONSerialization.data(withJSONObject: json).write(to: preferences)
    return (id, URL(fileURLWithPath: real, isDirectory: true))
  }

  /// The id Chrome gives a folder loaded without a `key` in its manifest: SHA-256 of its resolved path, the first 16 bytes
  /// as hex with 0–f written a–p (as measured on a real profile).
  static func unpackedExtensionID(forPath path: String) -> String {
    SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
      .map { String(UnicodeScalar(UInt8(97) + UInt8($0.hexDigitValue ?? 0))) }.joined()
  }

  /// A cookie store (v24, domain-hashed values) and a login, encrypted with `safeStoragePassword`.
  static func addSecrets(profile: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: profile.appendingPathComponent("Network"), withIntermediateDirectories: true)
    let crypto = ChromiumCookieDecryptor(password: safeStoragePassword)
    func hex(_ data: Data) -> String { "X'" + data.map { String(format: "%02X", $0) }.joined() + "'" }
    let future = Int64((Date().addingTimeInterval(86_400 * 30).timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
    let cookies = """
      CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
      INSERT INTO meta VALUES ('version', '24');
      CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, name TEXT NOT NULL, value TEXT NOT NULL, encrypted_value BLOB NOT NULL,
        path TEXT NOT NULL, expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL, is_httponly INTEGER NOT NULL, is_persistent INTEGER NOT NULL,
        samesite INTEGER NOT NULL);
      INSERT INTO cookies VALUES (0, '.e2e-import.example.com', 'e2e_sid', '', \(hex(crypto.encrypt("fixture", hostKey: ".e2e-import.example.com", hashPrefix: true))),
        '/', \(future), 1, 1, 1, 1);
      """
    try writeSQLite(profile.appendingPathComponent("Network/Cookies"), cookies)
    let logins = """
      CREATE TABLE logins (origin_url VARCHAR NOT NULL, username_value VARCHAR, password_value BLOB, signon_realm VARCHAR NOT NULL,
        blacklisted_by_user INTEGER NOT NULL);
      INSERT INTO logins VALUES ('https://e2e-import.example.com/login', 'e2e-user', \(hex(crypto.encrypt("e2e-pass", hostKey: "", hashPrefix: false))),
        'https://e2e-import.example.com/', 0);
      """
    try writeSQLite(profile.appendingPathComponent("Login Data"), logins)
  }

  /// A plain SQLite file with `sql` run in it, through GRDB (the app's SQLite, SQLCipher's build: nothing in Dew links
  /// the system's, so the two never run side by side).
  /// The site icons the fixture's `Favicons` holds, by page.
  static let pageIcons = ["https://mail.example.com/": "https://mail.example.com/mail.png",
                          "https://tracker.example.com/": "https://tracker.example.com/t.png",
                          "https://open-tab-1.example.com/": "https://open-tab-1.example.com/1.png"]

  /// A 32-pixel rounded square of `color` with `letter`, as PNG: an icon no site serves, so the one shown is the import's.
  static func iconPNG(_ color: NSColor, _ letter: String) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    color.setFill()
    NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 32, height: 32), xRadius: 7, yRadius: 7).fill()
    let text = NSAttributedString(string: letter, attributes: [.font: NSFont.systemFont(ofSize: 20, weight: .bold), .foregroundColor: NSColor.white])
    let size = text.size()
    text.draw(at: NSPoint(x: (32 - size.width) / 2, y: (32 - size.height) / 2))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:]) ?? Data()
  }

  static func writeSQLite(_ url: URL, _ sql: String) throws {
    let queue = try DatabaseQueue(path: url.path)
    try queue.writeWithoutTransaction { db in try db.execute(sql: sql) }
    try queue.close()
  }
}

/// Answers the import's Keychain asks from a script (nil = the user declined), counting them.
final class E2EScriptedKeychain: SafeStorageKeyProvider, @unchecked Sendable {
  private let lock = NSLock()
  private var answers: [String?]
  private var _asked = 0
  var asked: Int { lock.withLock { _asked } }
  init(answers: [String?]) { self.answers = answers }
  func safeStoragePassword(for browser: ImportBrowser) throws(BrowserImportError) -> String {
    let answer: String? = lock.withLock {
      _asked += 1
      return answers.isEmpty ? nil : answers.removeFirst()
    }
    guard let answer else { throw .keychainDenied }
    return answer
  }
}
