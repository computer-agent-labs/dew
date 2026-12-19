#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import CryptoKit
import DewCore
import Foundation

/// A stand-in for Apple's Passwords helper in E2E (no Apple account, no macOS panel): it speaks the helper's encrypted
/// commands (logins for a site, a password, a save) with a session of its own, and pairs through
/// `ApplePasswordsConnect.e2ePairing` (code `code`). `silent` makes it stop answering, as a helper that quit;
/// `asksToFill` is its word that it asks for Touch ID before it hands a password over; `keepsNothing` answers saves OK and
/// keeps nothing, as Apple's helper does after its panel's Not Now or for some sites. Each login has a date that a save
/// moves (`ModDate`), and `neverHosts` are sites the person chose Never for (its "Passwords not saved" entry).
final class E2EAppleHelper: ApplePasswordsTransport, @unchecked Sendable {
  static let code = "246810"
  let session = ApplePasswordsSession(tid: "e2e-\(UUID().uuidString.prefix(8))", key: Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
  private let lock = NSLock()
  private var loginsValue: [String: [(username: String, password: String)]]
  private var silentValue = false
  private var asksToFillValue = true
  private var keepsNothingValue = false
  private var neverHostsValue: Set<String> = []
  private var modified: [String: Int] = [:]
  private var clock = 0
  private var panelsValue = 0
  private(set) var codesShown = 0

  init(logins: [String: [(username: String, password: String)]] = [:]) {
    loginsValue = logins
  }

  var silent: Bool {
    get { lock.withLock { silentValue } }
    set { lock.withLock { silentValue = newValue } }
  }

  var asksToFill: Bool {
    get { lock.withLock { asksToFillValue } }
    set { lock.withLock { asksToFillValue = newValue } }
  }

  var keepsNothing: Bool {
    get { lock.withLock { keepsNothingValue } }
    set { lock.withLock { keepsNothingValue = newValue } }
  }

  var neverHosts: Set<String> {
    get { lock.withLock { neverHostsValue } }
    set { lock.withLock { neverHostsValue = newValue } }
  }

  /// The saves it got: each one Apple's helper would have shown its panel for.
  var panels: Int { lock.withLock { panelsValue } }

  var logins: [String: [(username: String, password: String)]] { lock.withLock { loginsValue } }

  /// The person saved a login in the Passwords app.
  func addLogin(host: String, username: String, password: String) { lock.withLock { loginsValue[host, default: []].append((username, password)) } }

  /// The person deleted the login in the Passwords app.
  func delete(host: String, username: String) { lock.withLock { loginsValue[host]?.removeAll { $0.username == username } } }

  /// The pairing `ApplePasswordsConnect` uses with this helper.
  var pairing: ApplePasswordsConnect.Pairing {
    ApplePasswordsConnect.Pairing(requestCode: { [self] in
      if silent { throw ApplePasswordsHelperFailure.notAnswering }
      lock.withLock { codesShown += 1 }
    }, verify: { [self] code in
      if silent { throw ApplePasswordsHelperFailure.notAnswering }
      guard code == Self.code else { throw ApplePasswordsClient.Failure.wrongCode }
      return session
    })
  }

  func send(_ message: Data, replies: Set<Int>) async throws -> Data {
    if silent { throw ApplePasswordsHelperFailure.notAnswering }
    let m = try JSONSerialization.jsonObject(with: message) as? [String: Any] ?? [:]
    let cmd = (m["cmd"] as? NSNumber)?.intValue ?? -1
    if cmd == 14 {
      return try json(["cmd": 14, "payload": ["canFillOneTimeCodes": true, "operatingSystem": ["majorVersion": 27, "minorVersion": 2]]])
    }
    let payload = try JSONSerialization.jsonObject(with: Data(((m["payload"] as? String) ?? "").utf8)) as? [String: Any] ?? [:]
    let smsg = payload["SMSG"] as? [String: Any] ?? [:]
    let sealed = Data(base64Encoded: smsg["SDATA"] as? String ?? "") ?? Data()
    // Requests: ciphertext, tag, then the 16-byte IV.
    let key = SymmetricKey(data: session.key.prefix(16))
    let iv = sealed.suffix(16), body = sealed.dropLast(16)
    let plain = try AES.GCM.open(.init(nonce: .init(data: iv), ciphertext: body.dropLast(16), tag: body.suffix(16)), using: key)
    let request = try JSONSerialization.jsonObject(with: plain) as? [String: Any] ?? [:]
    var reply: [String: Any] = ["STATUS": 0]
    lock.withLock {
      switch cmd {
      case 6 where keepsNothingValue: panelsValue += 1
      case 6:
        panelsValue += 1
        let host = request["NURL"] as? String ?? "", user = request["NUSR"] as? String ?? "", pwd = request["NPWD"] as? String ?? ""
        var site = loginsValue[host] ?? []
        if let at = site.firstIndex(where: { $0.username == user }) { site[at].password = pwd } else { site.append((user, pwd)) }
        loginsValue[host] = site
        clock += 1
        modified[host + "\u{1}" + user] = clock
      default:
        let host = request["URL"] as? String ?? ""
        let site = loginsValue[host] ?? []
        if site.isEmpty { reply["STATUS"] = 3 }
        if cmd == 4 { reply["RequiresUserAuthenticationToFill"] = asksToFillValue }
        for (k, login) in site.enumerated() where cmd == 4 || login.username == request["USR"] as? String {
          var entry: [String: Any] = ["USR": login.username, "sites": [host], "ModDate": "\(modified[host + "\u{1}" + login.username] ?? 0)"]
          if cmd == 5 { entry["PWD"] = login.password }
          reply["Entry_\(k)"] = entry
        }
        if cmd == 4, neverHostsValue.contains(host) {
          reply["STATUS"] = 0
          reply["Entry_\(site.count)"] = ["USR": ApplePasswordsClient.neverSavedEntry, "sites": [host]]
        }
      }
    }
    // Replies: the IV, then ciphertext and tag.
    let replyIV = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    let box = try AES.GCM.seal(try json(reply), using: key, nonce: .init(data: replyIV))
    let smsgOut = try json(["TID": session.tid, "SDATA": (replyIV + box.ciphertext + box.tag).base64EncodedString()])
    let payloadOut = try json(["QID": "e2e", "SMSG": String(decoding: smsgOut, as: UTF8.self)])
    return try json(["cmd": cmd, "payload": String(decoding: payloadOut, as: UTF8.self)])
  }

  private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
}
