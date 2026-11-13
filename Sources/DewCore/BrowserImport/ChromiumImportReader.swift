import Foundation
import GRDB

/// Readers for a Chromium-family profile directory (Chrome, Brave, Arc, Edge, Opera, Vivaldi, Sidekick). Pure and
/// synchronous: run them off the main actor.
public enum ChromiumImportReader {
  /// Chromium timestamps: microseconds since 1601-01-01 UTC.
  public static let windowsEpochOffset: Double = 11_644_473_600

  public static func date(chromeTime: Int64) -> Date? {
    guard chromeTime > 0 else { return nil }
    return Date(timeIntervalSince1970: Double(chromeTime) / 1_000_000 - windowsEpochOffset)
  }

  public static func chromeTime(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 + windowsEpochOffset) * 1_000_000)
  }

  // MARK: History

  /// Most recent visits first (`visits` ⨝ `urls`), http(s) only.
  public static func history(profile: URL, limit: Int = BrowserImporter.historyVisitLimit) throws -> [ImportedVisit] {
    try ImportFileAccess.withDatabaseCopy(of: profile.appendingPathComponent("History")) { db in
      let rows = try Row.fetchCursor(db, sql: """
        SELECT urls.url AS url, urls.title AS title, visits.visit_time AS time
        FROM visits JOIN urls ON urls.id = visits.url
        ORDER BY visits.visit_time DESC LIMIT ?
        """, arguments: [limit])
      var visits: [ImportedVisit] = []
      while let row = try rows.next() {
        guard let url: String = row["url"], BrowserImporter.isImportableURL(url),
              let date = date(chromeTime: row["time"] ?? 0) else { continue }
        visits.append(ImportedVisit(url: url, title: row["title"] ?? "", date: date))
      }
      return visits
    }
  }

  // MARK: Bookmarks

  /// `Bookmarks` JSON: `roots.bookmark_bar` → bar; `other`, `synced` → other. Vivaldi keeps its bar as a folder inside
  /// `bookmark_bar` (`meta_info.Bookmarkbar`): that folder is the bar, the rest of that root other bookmarks. Opera
  /// keeps "Other Bookmarks", "Unsorted Bookmarks" and its Speed Dials in `custom_root` (its trash and pinboards stay).
  public static func bookmarks(profile: URL) throws -> ImportedBookmarks {
    let url = profile.appendingPathComponent("Bookmarks")
    let data = try ImportFileAccess.readData(url)
    guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let roots = json["roots"] as? [String: Any] else { throw BrowserImportError.unreadable("Bookmarks file is not valid JSON") }
    func children(of object: Any?) -> [[String: Any]] { (object as? [String: Any])?["children"] as? [[String: Any]] ?? [] }
    var barItems = children(of: roots["bookmark_bar"])
    var otherItems: [[String: Any]] = []
    if let vivaldiBar = barItems.firstIndex(where: { ($0["meta_info"] as? [String: Any])?["Bookmarkbar"] as? String == "true" }) {
      otherItems = barItems.enumerated().filter { $0.offset != vivaldiBar }.map(\.element)
      barItems = children(of: barItems[vivaldiBar])
    }
    otherItems += children(of: roots["other"]) + children(of: roots["synced"])
    if let custom = roots["custom_root"] as? [String: Any] {
      for key in ["userRoot", "unsorted", "speedDial"] { otherItems += children(of: custom[key]) }
    }
    return ImportedBookmarks(bar: barItems.compactMap(node), other: otherItems.compactMap(node))
  }

  static func node(_ object: [String: Any]) -> ImportedBookmarkNode? {
    switch object["type"] as? String {
    case "url":
      guard let url = object["url"] as? String else { return nil }
      return .bookmark(title: object["name"] as? String ?? "", url: url)
    case "folder":
      let children = (object["children"] as? [[String: Any]] ?? []).compactMap(node)
      return .folder(title: object["name"] as? String ?? "", children: children)
    default:
      return nil
    }
  }

  // MARK: Extensions

  /// Default-installed / component extensions that shouldn't be offered (Web Store Payments, Docs Offline, Cast…).
  static let builtInExtensionIDs: Set<String> = [
    "nmmhkkegccagdldgiimedpiccmgmieda", "ghbmnnjooekpmoecnnnilnnbdlolhkhi", "pkedcjkdefgpdelpbcmbmeomcjbeemfm",
    "mhjfbmdgcfjbbpaeojofohoefgiehjai", "aapocclcgogkmnckokdopfmhonfmgoek", "aohghmighlieiainnegkcijnfilokake",
    "apdfllckaahabafndbhieahigkjlhalf", "blpcfgokakmgnkcojhhkbfbldkacnbeo", "felcaaldnbdncclmgdcncolpebgiejap",
    "coobgpohoikkiipiblmjeljniedjpjpf",
  ]

  public static func isExtensionID(_ string: String) -> Bool {
    string.count == 32 && string.allSatisfy { ("a"..."p").contains($0) }
  }

  /// Web Store extensions installed in the profile (`Extensions/<id>/<version>/manifest.json`), minus component and
  /// default-installed ones (per `Secure Preferences` / `Preferences` when available). Firefox / Safari aren't
  /// supported (the old "Firefox extensions" path hung the import).
  public static func extensions(profile: URL) throws -> [ImportedExtension] {
    let root = profile.appendingPathComponent("Extensions", isDirectory: true)
    let fm = FileManager.default
    guard fm.fileExists(atPath: root.path) else { throw BrowserImportError.notFound(root.path) }
    let ids: [String]
    do {
      ids = try fm.contentsOfDirectory(atPath: root.path).filter(isExtensionID).sorted()
    } catch {
      throw ImportFileAccess.classify(error, url: root)
    }
    let settings = extensionSettings(profile: profile)
    var result: [ImportedExtension] = []
    for id in ids where !builtInExtensionIDs.contains(id) {
      var enabled = true
      if let entry = settings[id] {
        enabled = isEnabled(entry)
        if entry["was_installed_by_default"] as? Bool == true || entry["was_installed_by_oem"] as? Bool == true { continue }
        if let location = entry["location"] as? Int, location != 1 { continue } // 1 = INTERNAL (Web Store)
        if let state = entry["state"] as? Int, state == 2 { continue } // uninstalled, pending cleanup
      }
      let versionDirectory = (try? fm.contentsOfDirectory(at: root.appendingPathComponent(id), includingPropertiesForKeys: nil))?
        .filter { fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
        .max { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
      guard let versionDirectory,
            let manifest = BrowserImportLocator.jsonObject(at: versionDirectory.appendingPathComponent("manifest.json")) else {
        continue
      }
      if manifest["theme"] != nil { continue } // themes aren't extensions
      // Another store's (Edge Add-ons, Opera's add-ons) or the browser's own: not on the Chrome Web Store by this id.
      if let update = manifest["update_url"] as? String, !isWebStoreUpdateURL(update) { continue }
      let name = localized(manifest["name"] as? String ?? id, manifest: manifest, directory: versionDirectory)
      result.append(ImportedExtension(id: id, name: name, iconFile: iconFile(manifest: manifest, directory: versionDirectory),
                                      manifest: installManifest(manifest), isEnabled: enabled))
    }
    return result
  }

  /// Off in the browser: Chrome keeps why in `disable_reasons` (a list of reasons since Chrome 130, a bit mask before;
  /// none or 0 when it's on), and older versions kept `state` 0 (off) / 1 (on).
  static func isEnabled(_ entry: [String: Any]) -> Bool {
    if let reasons = entry["disable_reasons"] as? [Any] { return reasons.isEmpty }
    if let mask = entry["disable_reasons"] as? Int { return mask == 0 }
    if let state = entry["state"] as? Int { return state != 0 }
    return true
  }

  /// The manifest the store's install call gets: the profile's, without the `key` Chrome writes into installed copies
  /// (the store's own manifests have none).
  static func installManifest(_ manifest: [String: Any]) -> String? {
    var manifest = manifest
    manifest["key"] = nil
    guard let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// The Chrome Web Store's update service, which every extension installed from it names in its manifest.
  static func isWebStoreUpdateURL(_ string: String) -> Bool {
    guard let host = URL(string: string)?.host?.lowercased() else { return false }
    return host == "clients2.google.com" || host == "update.googleapis.com"
  }

  static func extensionSettings(profile: URL) -> [String: [String: Any]] {
    var merged: [String: [String: Any]] = [:]
    for file in ["Preferences", "Secure Preferences"] {
      guard let json = BrowserImportLocator.jsonObject(at: profile.appendingPathComponent(file)),
            let settings = (json["extensions"] as? [String: Any])?["settings"] as? [String: Any] else { continue }
      for (id, value) in settings {
        guard let entry = value as? [String: Any] else { continue }
        merged[id, default: [:]].merge(entry) { _, new in new }
      }
    }
    return merged
  }

  /// Resolves `__MSG_key__` names through `_locales/<default_locale>/messages.json`.
  static func localized(_ string: String, manifest: [String: Any], directory: URL) -> String {
    guard string.hasPrefix("__MSG_"), string.hasSuffix("__") else { return string }
    let key = String(string.dropFirst(6).dropLast(2)).lowercased()
    let locales = [manifest["default_locale"] as? String, "en", "en_US"].compactMap { $0 }
    for locale in locales {
      guard let messages = BrowserImportLocator.jsonObject(at: directory.appendingPathComponent("_locales/\(locale)/messages.json")) else { continue }
      for (messageKey, value) in messages where messageKey.lowercased() == key {
        if let message = (value as? [String: Any])?["message"] as? String, !message.isEmpty { return message }
      }
    }
    return string
  }

  static func iconFile(manifest: [String: Any], directory: URL) -> URL? {
    guard let icons = manifest["icons"] as? [String: Any] else { return nil }
    let best = icons.compactMap { key, value -> (Int, String)? in
      guard let size = Int(key), let path = value as? String else { return nil }
      return (size, path)
    }.max { $0.0 < $1.0 }
    guard let best else { return nil }
    let url = directory.appendingPathComponent(best.1)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  // MARK: Cookies

  /// Reads and decrypts the cookie store: the `Network/Cookies` location, the Chrome 130+ domain-hash prefix for every
  /// browser, session cookies kept as session cookies (not arriving expired), and HttpOnly / SameSite / host-only
  /// preserved.
  public static func cookies(profile: URL, decryptor: ChromiumCookieDecryptor, now: Date = Date()) throws -> (cookies: [LegacyCookie], undecryptable: Int) {
    try cookies(profile: profile, makeDecryptor: { decryptor }, now: now)
  }

  /// `makeDecryptor` is called once, at the first encrypted value (it asks the Keychain): a store without any
  /// encrypted value never brings the prompt up.
  public static func cookies(profile: URL, makeDecryptor: () throws -> ChromiumCookieDecryptor,
                             now: Date = Date()) throws -> (cookies: [LegacyCookie], undecryptable: Int) {
    try ImportFileAccess.withDatabaseCopy(of: BrowserImportLocator.chromiumCookieDatabase(in: profile)) { db in
      var version: Int?
      if try db.tableExists("meta") {
        version = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'version'").flatMap { Int($0) }
      }
      var decryptor: ChromiumCookieDecryptor?
      let columns = Set(try db.columns(in: "cookies").map(\.name))
      func column(_ names: String...) -> String? { names.first(where: columns.contains) }
      let secure = column("is_secure", "secure") ?? "0"
      let httpOnly = column("is_httponly", "httponly") ?? "0"
      let persistent = column("is_persistent", "persistent", "has_expires") ?? "1"
      let sameSite = column("samesite", "firstpartyonly") ?? "-1"
      let creation = column("creation_utc") ?? "0"
      let rows = try Row.fetchCursor(db, sql: """
        SELECT host_key, name, value, encrypted_value, path, expires_utc, \(creation) AS creation,
               \(secure) AS secure, \(httpOnly) AS httponly, \(persistent) AS persistent, \(sameSite) AS samesite
        FROM cookies
        """)
      var cookies: [LegacyCookie] = []
      var undecryptable = 0
      while let row = try rows.next() {
        let host: String = row["host_key"] ?? ""
        let name: String = row["name"] ?? ""
        guard !host.isEmpty else { continue }
        let isPersistent = (row["persistent"] as Int64? ?? 1) != 0
        let expires = isPersistent ? date(chromeTime: row["expires_utc"] ?? 0) : nil
        if let expires, expires <= now { continue }
        var value: String = row["value"] ?? ""
        let encrypted: Data = row["encrypted_value"] ?? Data()
        if !encrypted.isEmpty {
          if decryptor == nil {
            decryptor = try makeDecryptor()
            if decryptor?.databaseVersion == nil { decryptor?.databaseVersion = version }
          }
          guard let decrypted = decryptor?.decrypt(encrypted, hostKey: host) else { undecryptable += 1; continue }
          value = decrypted
        }
        let isSecure = (row["secure"] as Int64? ?? 0) != 0
        let sameSitePolicy: LegacyCookie.SameSite
        switch row["samesite"] as Int64? ?? -1 {
        case 0: sameSitePolicy = isSecure ? .none : .unspecified // Chromium rejects SameSite=None without Secure
        case 1: sameSitePolicy = .lax
        case 2: sameSitePolicy = .strict
        default: sameSitePolicy = .unspecified
        }
        cookies.append(LegacyCookie(domain: host, name: name, path: row["path"] ?? "/", value: value, isSecure: isSecure,
                                    isHTTPOnly: (row["httponly"] as Int64? ?? 0) != 0, sameSite: sameSitePolicy,
                                    expiresDate: expires, creationDate: date(chromeTime: row["creation"] ?? 0)))
      }
      return (cookies, undecryptable)
    }
  }

  /// Sites with cookies (no decryption, no Keychain): for the summary before an import.
  public static func cookieSiteCount(profile: URL) throws -> Int {
    try ImportFileAccess.withDatabaseCopy(of: BrowserImportLocator.chromiumCookieDatabase(in: profile)) { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT LTRIM(host_key, '.')) FROM cookies") ?? 0
    }
  }

  // MARK: Passwords

  /// `Login Data` (this Mac's) and `Login Data For Account` (the browser account's), never-save entries skipped, the
  /// first of each (site, username) kept. Values are "v10" + AES-128-CBC with the same key as cookies (no domain hash).
  /// `makeDecryptor` is called once, at the first encrypted password.
  public static func passwords(profile: URL, makeDecryptor: () throws -> ChromiumCookieDecryptor) throws -> (passwords: [ImportedPassword], undecryptable: Int) {
    let files = ["Login Data", "Login Data For Account"].map { profile.appendingPathComponent($0) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
    guard !files.isEmpty else { throw ImportFileAccess.missingFileError(profile.appendingPathComponent("Login Data")) }
    var decryptor: ChromiumCookieDecryptor?
    var result: [ImportedPassword] = []
    var seen = Set<String>()
    var undecryptable = 0
    for file in files {
      try ImportFileAccess.withDatabaseCopy(of: file) { db in
        guard try db.tableExists("logins") else { return }
        let columns = Set(try db.columns(in: "logins").map(\.name))
        let filter = columns.contains("blacklisted_by_user") ? "WHERE blacklisted_by_user = 0" : ""
        let rows = try Row.fetchCursor(db, sql: "SELECT origin_url, username_value, password_value FROM logins \(filter)")
        while let row = try rows.next() {
          let username: String = row["username_value"] ?? ""
          let encrypted: Data = row["password_value"] ?? Data()
          guard !username.isEmpty, !encrypted.isEmpty, let host = PasswordCSV.host(fromCSVValue: row["origin_url"] ?? "") else { continue }
          let key = "\(host)\u{1}\(username)"
          guard !seen.contains(key) else { continue }
          if decryptor == nil { decryptor = try makeDecryptor() }
          guard let password = decryptor?.decryptPassword(encrypted), !password.isEmpty else { undecryptable += 1; continue }
          seen.insert(key)
          result.append(ImportedPassword(host: host, username: username, password: password))
        }
      }
    }
    return (result, undecryptable)
  }

  /// Saved logins (no decryption, no Keychain): for the summary before an import.
  public static func passwordCount(profile: URL) throws -> Int {
    let files = ["Login Data", "Login Data For Account"].map { profile.appendingPathComponent($0) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
    guard !files.isEmpty else { throw ImportFileAccess.missingFileError(profile.appendingPathComponent("Login Data")) }
    var total = 0
    for file in files {
      total += try ImportFileAccess.withDatabaseCopy(of: file) { db in
        guard try db.tableExists("logins") else { return 0 }
        let columns = Set(try db.columns(in: "logins").map(\.name))
        let filter = columns.contains("blacklisted_by_user") ? "AND blacklisted_by_user = 0" : ""
        return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM logins WHERE username_value != '' AND length(password_value) > 0 \(filter)") ?? 0
      }
    }
    return total
  }

  // MARK: Counts

  /// Distinct pages in `History` (for the summary).
  public static func historyCount(profile: URL) throws -> Int {
    try ImportFileAccess.withDatabaseCopy(of: profile.appendingPathComponent("History")) { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM urls WHERE url LIKE 'http%'") ?? 0
    }
  }
}
