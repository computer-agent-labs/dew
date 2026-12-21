import CryptoKit
import Foundation

/// The pairing's encryption (`ApplePasswordsSession.swift` has the pairing itself, which the keeper holds too).
extension ApplePasswordsSession {
  /// A message for the helper: AES-GCM, a fresh 16-byte IV after the ciphertext and its tag (the layout the helper's
  /// own extension sends).
  func seal(_ plaintext: Data) throws -> Data {
    let iv = ApplePasswordsSRP.randomBytes(16)
    let box = try AES.GCM.seal(plaintext, using: symmetricKey, nonce: AES.GCM.Nonce(data: iv))
    return box.ciphertext + box.tag + iv
  }

  /// A message from the helper: its 16-byte IV first, then the ciphertext and the 16-byte tag (the layout the helper
  /// sends back, which differs from the one it's sent).
  func open(_ sealed: Data) throws -> Data {
    guard sealed.count >= 32 else { throw ApplePasswordsClient.Failure.unreadable("short message") }
    let bytes = Data(sealed)
    let iv = bytes.prefix(16), rest = bytes.dropFirst(16)
    let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: rest.dropLast(16), tag: rest.suffix(16))
    return try AES.GCM.open(box, using: symmetricKey)
  }

  fileprivate var symmetricKey: SymmetricKey { SymmetricKey(data: key.prefix(16)) }
}

/// Apple Passwords, read and written through Apple's Passwords helper in the protocol its iCloud Passwords extension
/// speaks. Pairing (once per Mac): `requestCode()` makes macOS show a 6-digit code, `verify(code:)` checks the code the
/// person typed and makes the session. Then each command goes out encrypted with the session's key, and only a reply
/// Dew can read is used: anything else throws, and Dew fills nothing from it.
public actor ApplePasswordsClient {
  public enum Failure: Error, Equatable, Sendable {
    /// The code the person typed isn't the one macOS showed. The helper makes a new one for the next try.
    case wrongCode
    /// There's no pairing, or the helper no longer knows it: connect again.
    case notPaired
    /// The helper answered with a status other than success (its numbers: 1 failed, 2 bad parameter, 4 can't delete,
    /// 5 can't save, 6 bad message, 7 duplicate, 8 unsupported).
    case status(Int)
    /// A reply Dew can't read: not the shape it knows, another session's, or one that doesn't decrypt.
    case unreadable(String)
  }

  /// A saved login, as the helper gives it: the username, the sites it's for, and its password when asked for one.
  public struct Login: Equatable, Sendable {
    public var username: String
    public var sites: [String]
    public var password: String?
    /// When it last changed, as the helper writes it (its `ModDate`, else its `CDate`); nil when it gives neither.
    public var modified: String?

    public init(username: String, sites: [String], password: String? = nil, modified: String? = nil) {
      self.username = username
      self.sites = sites
      self.password = password
      self.modified = modified
    }
  }

  /// The entry the helper lists for a site the person chose Never for (Safari's "Never for This Website"): no login,
  /// and no save is offered there. Its spaces are no-break spaces.
  public static let neverSavedEntry = "Passwords\u{a0}not\u{a0}saved"

  /// The name the helper is told the browser has (the code panel names the browser from its own process, not this).
  static let browserName = "Dew"
  static let protocolVersion = "1.0"

  private let transport: any ApplePasswordsTransport
  private let srpGroup: ApplePasswordsSRP.Group
  public private(set) var session: ApplePasswordsSession?
  /// The helper run `session` was made with: the only one that knows it.
  private var pairedRun: Int?
  /// The pairing under way: from `requestCode()` until `verify(code:)` succeeds or a new code is asked for.
  private var pending: (srp: ApplePasswordsSRP, salt: Data, serverKey: Data)?

  public init(transport: any ApplePasswordsTransport, session: ApplePasswordsSession? = nil) {
    self.init(transport: transport, session: session, srpGroup: .rfc5054_3072)
  }

  /// Tests swap in a smaller SRP group where the test checks the protocol or store rather than 3072-bit math.
  init(transport: any ApplePasswordsTransport, session: ApplePasswordsSession? = nil,
       srpGroup: ApplePasswordsSRP.Group) {
    self.transport = transport
    self.srpGroup = srpGroup
    self.session = session
    pairedRun = session == nil ? nil : transport.run
  }

  public func forget() {
    session = nil
    pairedRun = nil
    pending = nil
  }

  // MARK: Before pairing

  /// Starts pairing: macOS shows its panel with a 6-digit code ("Enable Password AutoFill for "Dew"").
  public func requestCode() async throws {
    let srp = ApplePasswordsSRP.start(group: srpGroup)
    let pake = try OrderedJSON.object([("TID", .string(srp.username)), ("MSG", .int(0)),
                                       ("A", .string(srp.publicKey.base64EncodedString())),
                                       ("VER", .string(Self.protocolVersion)), ("PROTO", .ints([1]))])
    let message = try OrderedJSON.object([
      ("cmd", .int(2)),
      ("msg", .raw(OrderedJSON.object([("QID", .string("m0")), ("HSTBRSR", .string(Self.browserName)),
                                      ("PAKE", .string(pake.base64EncodedString()))]))),
    ])
    let reply = try await handshake(transport.send(message, replies: [2]))
    guard reply["TID"] as? String == srp.username else { throw Failure.unreadable("another session's reply") }
    guard String(describing: reply["MSG"] ?? "") == "1",
          let b = (reply["B"] as? String).flatMap({ Data(base64Encoded: $0) }),
          let s = (reply["s"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw Failure.unreadable("no B or salt") }
    pending = (srp, s, b)
  }

  /// Checks the code the person typed against the pairing `requestCode()` started; on success the session is made.
  @discardableResult
  public func verify(code: String) async throws -> ApplePasswordsSession {
    guard let pending else { throw Failure.notPaired }
    let proof: ApplePasswordsSRP.Proof
    do { proof = try pending.srp.proof(code: code, salt: pending.salt, serverPublicKey: pending.serverKey) } catch {
      self.pending = nil
      throw Failure.unreadable("the helper's key")
    }
    let pake = try OrderedJSON.object([("TID", .string(pending.srp.username)), ("MSG", .int(2)),
                                       ("M", .string(proof.clientProof.base64EncodedString()))])
    let message = try OrderedJSON.object([
      ("cmd", .int(2)),
      ("msg", .raw(OrderedJSON.object([("HSTBRSR", .string(Self.browserName)), ("QID", .string("m2")),
                                      ("PAKE", .string(pake.base64EncodedString()))]))),
    ])
    let reply = try await handshake(transport.send(message, replies: [2]))
    guard reply["TID"] as? String == pending.srp.username, String(describing: reply["MSG"] ?? "") == "3" else {
      throw Failure.unreadable("not the code's answer")
    }
    let error = (reply["ErrCode"] as? NSNumber)?.intValue ?? 0
    if error == 1 {
      // The helper's code is used up: the next try asks for a new one.
      self.pending = nil
      throw Failure.wrongCode
    }
    guard error == 0 else { throw Failure.status(error) }
    guard let hamk = (reply["HAMK"] as? String).flatMap({ Data(base64Encoded: $0) }),
          hamk == proof.expectedServerProof else { throw Failure.unreadable("the helper's proof") }
    let session = ApplePasswordsSession(tid: pending.srp.username, key: proof.sessionKey)
    self.session = session
    pairedRun = transport.run
    self.pending = nil
    return session
  }

  // MARK: After pairing

  /// A site's logins (no passwords), and whether the helper asks before it hands one over.
  public struct SiteLogins: Equatable, Sendable {
    public var logins: [Login]
    /// The helper's `RequiresUserAuthenticationToFill`: Touch ID can answer and "Use Touch ID for autofilling passwords"
    /// is on, so it asks before it hands over a password (`password(host:username:)`). False: it hands one over unasked.
    public var asksToFill: Bool
    /// The person chose Never for the site (`neverSavedEntry`): Dew sends no save there.
    public var neverSaves = false
  }

  /// The logins saved for `host` (no passwords), and whether a fill of one asks.
  public func siteLogins(host: String) async throws -> SiteLogins {
    let reply = try await command(4, query: "CmdGetLoginNames4URL", url: host, [("ACT", .int(5)), ("URL", .string(host))])
    return SiteLogins(logins: Self.logins(reply), asksToFill: (reply["RequiresUserAuthenticationToFill"] as? NSNumber)?.boolValue ?? false,
                      neverSaves: Self.entries(reply).contains { $0["USR"] as? String == Self.neverSavedEntry })
  }

  /// `username`'s login for `host`, with its password; nil when there's none.
  public func password(host: String, username: String) async throws -> Login? {
    let all = try Self.logins(await command(5, query: "CmdGetPassword4LoginName", url: host,
                                            [("ACT", .int(2)), ("URL", .string(host)), ("USR", .string(username))]))
    return all.first { $0.username == username && $0.password != nil }
  }

  /// Saves `username`'s login for `host` in the Passwords app: a "maybe add", naming no login it replaces, as the iCloud
  /// Passwords extension sends it. The helper works out whether it's a new login or a new password for a saved one, and
  /// its own panel asks to save or update.
  public func save(host: String, username: String, password: String) async throws {
    _ = try await command(6, query: "CmdSetPassword4LoginName_URL", url: nil, [
      ("ACT", .int(4)), ("URL", .string("")), ("USR", .string("")), ("PWD", .string("")),
      ("NURL", .string(host)), ("NUSR", .string(username)), ("NPWD", .string(password)),
    ], replies: [6, 4])
  }

  /// Sends one encrypted command and returns its decrypted reply (status 0, or 3: nothing matched).
  private func command(_ cmd: Int, query: String, url: String?, _ fields: [(String, OrderedJSON.Value)],
                       replies: Set<Int>? = nil) async throws -> [String: Any] {
    guard let session, let pairedRun else { throw Failure.notPaired }
    // A helper that quit took the pairing with it: the one started next would leave the message unanswered.
    guard transport.run == pairedRun else {
      forget()
      throw Failure.notPaired
    }
    let sdata = try session.seal(OrderedJSON.object(fields))
    let payload = try OrderedJSON.object([("QID", .string(query)), ("SMSG", .raw(OrderedJSON.object([
      ("TID", .string(session.tid)), ("SDATA", .string(sdata.base64EncodedString())),
    ])))])
    var envelope: [(String, OrderedJSON.Value)] = [("cmd", .int(cmd)), ("tabId", .int(0)), ("frameId", .int(0))]
    if let url { envelope.append(("url", .string(url))) }
    envelope.append(("payload", .string(String(decoding: payload, as: UTF8.self))))
    let sent: Data
    do { sent = try await transport.send(OrderedJSON.object(envelope), replies: replies ?? [cmd]) } catch {
      // No answer, and the run that knew the pairing has ended (it quit, or it was stopped for taking too long).
      if transport.run != pairedRun {
        forget()
        throw Failure.notPaired
      }
      throw error
    }
    let reply = try object(sent)
    guard let raw = reply["payload"] else {
      let status = (reply["STATUS"] as? NSNumber)?.intValue
      if status == 9 { throw Failure.notPaired }
      throw status.map { $0 == 0 ? Failure.unreadable("no payload") : Failure.status($0) } ?? Failure.unreadable("no payload")
    }
    let payloadObject = try (raw as? String).map { try object(Data($0.utf8)) } ?? (raw as? [String: Any])
    let smsgRaw = payloadObject?["SMSG"]
    let smsg = try (smsgRaw as? String).map { try object(Data($0.utf8)) } ?? (smsgRaw as? [String: Any])
    guard let smsg else { throw Failure.unreadable("no SMSG") }
    guard smsg["TID"] as? String == session.tid else { throw Failure.unreadable("another session's reply") }
    guard let sealed = (smsg["SDATA"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
      throw Failure.unreadable("no SDATA")
    }
    let plain: Data
    do { plain = try session.open(sealed) } catch { throw Failure.unreadable("doesn't decrypt") }
    let answer = try object(plain)
    let status = (answer["STATUS"] as? NSNumber)?.intValue ?? -1
    switch status {
    case 0, 3: return answer
    case 9: throw Failure.notPaired
    default: throw Failure.status(status)
    }
  }

  // MARK: Replies

  /// A handshake reply's PAKE: base64 of JSON.
  private func handshake(_ data: Data) throws -> [String: Any] {
    let reply = try object(data)
    if let error = reply["error"] as? String { throw Failure.unreadable(error) }
    let payload = try (reply["payload"] as? String).map { try object(Data($0.utf8)) } ?? (reply["payload"] as? [String: Any])
    guard let pake = (payload?["PAKE"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
      throw Failure.unreadable("no PAKE")
    }
    return try object(pake)
  }

  /// A reply's entries: an `Entries` list, or `Entry_0`, `Entry_1`… in number order.
  static func entries(_ reply: [String: Any]) -> [[String: Any]] {
    let entries: [Any]
    if let list = reply["Entries"] as? [Any] {
      entries = list
    } else {
      entries = reply.compactMap { key, value -> (Int, Any)? in
        guard key.hasPrefix("Entry_"), let n = Int(key.dropFirst(6)) else { return nil }
        return (n, value)
      }.sorted { $0.0 < $1.0 }.map(\.1)
    }
    return entries.compactMap { $0 as? [String: Any] }
  }

  /// Logins from a reply. Entries without a username are skipped, and so is a site's Never (`neverSavedEntry`).
  static func logins(_ reply: [String: Any]) -> [Login] {
    entries(reply).compactMap { entry in
      guard let username = entry["USR"] as? String, username != neverSavedEntry else { return nil }
      let sites = (entry["sites"] as? [Any])?.compactMap { $0 as? String } ?? (entry["sites"] as? String).map { [$0] } ?? []
      let modified = (entry["ModDate"] ?? entry["CDate"]).map { String(describing: $0) }
      return Login(username: username, sites: sites, password: entry["PWD"] as? String, modified: modified)
    }
  }

  private func object(_ data: Data) throws -> [String: Any] {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw Failure.unreadable("not a JSON object")
    }
    return object
  }

  private func json(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
  }
}

/// JSON objects with their keys in a set order, as the helper's own extension writes them.
enum OrderedJSON {
  enum Value {
    case string(String)
    case int(Int)
    case ints([Int])
    /// Already JSON.
    case raw(Data)
  }

  static func object(_ fields: [(String, Value)]) throws -> Data {
    var out = Data("{".utf8)
    for (index, (key, value)) in fields.enumerated() {
      if index > 0 { out.append(Data(",".utf8)) }
      out.append(try fragment(key))
      out.append(Data(":".utf8))
      switch value {
      case .string(let s): out.append(try fragment(s))
      case .int(let n): out.append(Data(String(n).utf8))
      case .ints(let ns): out.append(Data("[\(ns.map(String.init).joined(separator: ","))]".utf8))
      case .raw(let data): out.append(data)
      }
    }
    out.append(Data("}".utf8))
    return out
  }

  private static func fragment(_ s: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])
  }
}
