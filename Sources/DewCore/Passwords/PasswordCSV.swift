import Foundation

/// Password CSV import / export (url, username, password columns). Reads the exports of the
/// Passwords app / Safari ("Title,URL,Username,Password,Notes,OTPAuth" — including logins SigmaOS saved,
/// which live there), Chrome / Edge / Brave / Arc ("name,url,username,password,note"), Firefox, 1Password and Bitwarden
/// ("login_uri,login_username,login_password"). Writes Chrome's format, which all of them import.
public enum PasswordCSV {
  public struct Row: Equatable, Sendable {
    public var host: String
    public var username: String
    public var password: String
    public init(host: String, username: String, password: String) {
      self.host = host
      self.username = username
      self.password = password
    }
  }

  public struct Parsed: Equatable, Sendable {
    public var rows: [Row]
    /// Lines without a usable website / username / password (skipped).
    public var skipped: Int
  }

  public enum ParseError: Error, Equatable, Sendable, CustomStringConvertible {
    case empty
    /// No url / username / password columns (old: "File is invalid. Try again?").
    case missingColumns

    public var description: String {
      switch self {
      case .empty: return "The file is empty"
      case .missingColumns: return "File is invalid. Try again?"
      }
    }
  }

  static let urlColumns = ["url", "website", "login_uri", "web site", "origin", "hostname", "uri", "login url"]
  static let usernameColumns = ["username", "login_username", "login", "user", "user name", "email", "login name"]
  static let passwordColumns = ["password", "login_password", "pass"]

  public static func credentials(fromCSV text: String) throws(ParseError) -> Parsed {
    let table = parse(text)
    guard let header = table.first else { throw .empty }
    let names = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    func column(_ candidates: [String]) -> Int? { candidates.lazy.compactMap { names.firstIndex(of: $0) }.first }
    guard let urlIndex = column(urlColumns), let userIndex = column(usernameColumns), let passIndex = column(passwordColumns) else {
      throw .missingColumns
    }
    var rows: [Row] = []
    var seen = Set<String>()
    var skipped = 0
    for record in table.dropFirst() {
      if record.allSatisfy({ $0.isEmpty }) { continue }
      guard let rawURL = record[safe: urlIndex], let host = host(fromCSVValue: rawURL),
            let username = record[safe: userIndex], !username.isEmpty,
            let password = record[safe: passIndex], !password.isEmpty else {
        skipped += 1
        continue
      }
      // Last occurrence wins for duplicated (host, username).
      let key = "\(host)\u{1}\(username)"
      if seen.contains(key) { rows.removeAll { $0.host == host && $0.username == username } }
      seen.insert(key)
      rows.append(Row(host: host, username: username, password: password))
    }
    return Parsed(rows: rows, skipped: skipped)
  }

  /// "https://github.com/login" → "github.com"; "github.com" → "github.com"; android:// / chrome:// → nil.
  static func host(fromCSVValue value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.contains("://") {
      guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
      return url.host.flatMap(SiteMatching.normalizedHost)
    }
    return URL(string: "https://\(trimmed)")?.host.flatMap(SiteMatching.normalizedHost)
  }

  /// RFC 4180 parser (quoted fields, doubled quotes, CRLF / LF, embedded newlines); strips a UTF-8 BOM.
  public static func parse(_ text: String) -> [[String]] {
    var records: [[String]] = []
    var record: [String] = []
    var field = ""
    var inQuotes = false
    var fieldStarted = false
    var iterator = (text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text).unicodeScalars.makeIterator()
    var pending: Unicode.Scalar?
    func next() -> Unicode.Scalar? {
      if let scalar = pending { pending = nil; return scalar }
      return iterator.next()
    }
    func endField() { record.append(field); field = ""; fieldStarted = false }
    func endRecord() { endField(); records.append(record); record = [] }
    while let scalar = next() {
      if inQuotes {
        if scalar == "\"" {
          if let following = next() {
            if following == "\"" { field.unicodeScalars.append("\"") } else { inQuotes = false; pending = following }
          } else {
            inQuotes = false
          }
        } else {
          field.unicodeScalars.append(scalar)
        }
        continue
      }
      switch scalar {
      case "\"" where !fieldStarted && field.isEmpty:
        inQuotes = true
        fieldStarted = true
      case ",":
        endField()
      case "\r":
        if let following = next(), following != "\n" { pending = following }
        endRecord()
      case "\n":
        endRecord()
      default:
        field.unicodeScalars.append(scalar)
        fieldStarted = true
      }
    }
    if fieldStarted || !field.isEmpty || !record.isEmpty { endRecord() }
    return records
  }

  /// Chrome-format export: `name,url,username,password,note`.
  public static func export(_ entries: [(credential: SavedCredential, password: String)]) -> String {
    var lines = ["name,url,username,password,note"]
    for entry in entries.sorted(by: { ($0.credential.host, $0.credential.username) < ($1.credential.host, $1.credential.username) }) {
      let c = entry.credential
      lines.append([c.prettyHost, "https://\(c.host)/", c.username, entry.password, c.label].map(quote).joined(separator: ","))
    }
    return lines.joined(separator: "\n") + "\n"
  }

  static func quote(_ value: String) -> String {
    guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) || value.hasPrefix(" ") || value.hasSuffix(" ") else {
      return value
    }
    return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
  }
}
