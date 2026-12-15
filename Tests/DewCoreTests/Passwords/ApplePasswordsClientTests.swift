import BigInt
import CryptoKit
import XCTest
@testable import DewCore

/// Apple Passwords' client against a fake of Apple's Passwords helper that does the helper's side on its own: its SRP
/// (the verifier from the code it showed, its B, its check of M, its HAMK) and its encryption (requests with the IV after
/// the ciphertext, replies with it first). Then the helper as a real process: the framing, and what Dew does when it
/// quits or doesn't answer.
final class ApplePasswordsClientTests: XCTestCase {
  func testPairsWithTheShownCodeAndReadsLogins() async throws {
    let helper = FakeAppleHelper(code: "482913", logins: [
      "github.com": [["USR": "octo", "PWD": "hunter2", "sites": ["github.com"]], ["USR": "work", "PWD": "s3cret", "sites": "github.com"]],
    ])
    let client = ApplePasswordsClient(transport: helper)
    let capabilities = try await client.capabilities()
    XCTAssertTrue(capabilities.canFillOneTimeCodes)
    XCTAssertEqual(capabilities.macOSVersion?.majorVersion, 27)

    try await client.requestCode()
    let session = try await client.verify(code: "482913")
    XCTAssertEqual(session.key, helper.sessionKey, "both sides made the same key")

    let logins = try await client.logins(host: "github.com")
    XCTAssertEqual(logins.map(\.username), ["octo", "work"], "Entry_0, Entry_1… in number order")
    XCTAssertEqual(logins.map(\.sites), [["github.com"], ["github.com"]], "a single site as a string too")
    XCTAssertNil(logins.first?.password, "the list carries no passwords")
    let login = try await client.password(host: "github.com", username: "work")
    XCTAssertEqual(login?.password, "s3cret")
    let none = try await client.logins(host: "example.com")
    XCTAssertEqual(none, [], "status 3: nothing saved for the site")
  }

  /// A wrong code: the helper's code is used up, so the next try starts with a new one.
  func testAWrongCodeNeedsANewCode() async throws {
    let helper = FakeAppleHelper(code: "482913")
    let client = ApplePasswordsClient(transport: helper)
    try await client.requestCode()
    await assertThrows(.wrongCode) { try await client.verify(code: "111111") }
    await assertThrows(.notPaired) { try await client.verify(code: "482913") }
    try await client.requestCode()
    try await client.verify(code: "482913")
  }

  /// Dew never trusts a reply it can't check: a HAMK that isn't the helper's proof, another session's reply, or one that
  /// doesn't decrypt.
  func testRepliesDewCantCheckAreRefused() async throws {
    let forged = FakeAppleHelper(code: "000001")
    forged.forgeHAMK = true
    let client = ApplePasswordsClient(transport: forged)
    try await client.requestCode()
    await assertThrows(.unreadable("the helper's proof")) { try await client.verify(code: "000001") }
    let noSession = await client.session
    XCTAssertNil(noSession)

    let helper = FakeAppleHelper(code: "000001", logins: ["a.com": [["USR": "u", "PWD": "p"]]])
    let paired = ApplePasswordsClient(transport: helper)
    try await paired.requestCode()
    try await paired.verify(code: "000001")
    helper.replyTID = "someone else"
    await assertThrows(.unreadable("another session's reply")) { _ = try await paired.logins(host: "a.com") }
    helper.replyTID = nil
    helper.replyKey = Data(repeating: 9, count: 32)
    await assertThrows(.unreadable("doesn't decrypt")) { _ = try await paired.logins(host: "a.com") }
    helper.replyKey = nil
    helper.status = 9
    await assertThrows(.notPaired) { _ = try await paired.logins(host: "a.com") }
    helper.status = 1
    await assertThrows(.status(1)) { _ = try await paired.logins(host: "a.com") }
  }

  /// The helper as a process: one framed message out, one back (`cat` hands Dew's own message back).
  func testFramesOverARealProcess() async throws {
    let transport = ApplePasswordsProcessTransport(executable: { URL(fileURLWithPath: "/bin/cat") }, arguments: [])
    let long = String(repeating: "x", count: 70_000)
    for message in [#"{"cmd":14}"#, #"{"cmd":4,"payload":"\#(long)"}"#] {
      let reply = try await transport.send(Data(message.utf8), replies: [14, 4])
      XCTAssertEqual(String(decoding: reply, as: UTF8.self), message)
    }
    transport.stop()
  }

  /// A helper that quits, or doesn't answer in time, is "not answering"; no helper at all is its own answer.
  func testAHelperThatQuitsOrHangsIsNotAnswering() async {
    for path in ["/usr/bin/true", "/bin/sleep"] {
      let transport = ApplePasswordsProcessTransport(executable: { URL(fileURLWithPath: path) }, arguments: ["5"],
                                                     timeout: .milliseconds(300))
      do {
        _ = try await transport.send(Data(#"{"cmd":14}"#.utf8), replies: [14])
        XCTFail("\(path) answered")
      } catch {
        XCTAssertEqual(error as? ApplePasswordsHelperFailure, .notAnswering, path)
      }
      transport.stop()
    }
    let none = ApplePasswordsProcessTransport(executable: { nil })
    do {
      _ = try await none.send(Data("{}".utf8), replies: [14])
      XCTFail("answered without a helper")
    } catch {
      XCTAssertEqual(error as? ApplePasswordsHelperFailure, .noHelper)
    }
  }

  func testFramesSplitAcrossReads() async throws {
    let reader = FrameReader()
    var bytes = Data()
    for message in ["{\"a\":1}", "{\"b\":22}"] {
      bytes.append(contentsOf: withUnsafeBytes(of: UInt32(message.utf8.count).littleEndian) { Data($0) })
      bytes.append(Data(message.utf8))
    }
    for byte in bytes { reader.append(Data([byte])) }
    let far = ContinuousClock.now + .seconds(5)
    let first = try await reader.next(before: far), second = try await reader.next(before: far)
    XCTAssertEqual(first.map { String(decoding: $0, as: UTF8.self) }, "{\"a\":1}")
    XCTAssertEqual(second.map { String(decoding: $0, as: UTF8.self) }, "{\"b\":22}")
    reader.close()
    let closed = try await reader.next(before: far)
    XCTAssertNil(closed)
  }

  func testTheHelpersManifestNamesIt() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let manifest = folder.appendingPathComponent("m.json")
    try Data(#"{"name":"com.apple.passwordmanager","path":"/System/Helper.app/Contents/MacOS/Helper","type":"stdio"}"#.utf8)
      .write(to: manifest)
    XCTAssertEqual(ApplePasswordsProcessTransport.helper(manifest: manifest.path)?.path, "/System/Helper.app/Contents/MacOS/Helper")
    XCTAssertNil(ApplePasswordsProcessTransport.helper(manifest: folder.appendingPathComponent("none.json").path))
  }

  private func assertThrows(_ expected: ApplePasswordsClient.Failure, file: StaticString = #filePath, line: UInt = #line,
                            _ body: () async throws -> Void) async {
    do {
      try await body()
      XCTFail("no error, expected \(expected)", file: file, line: line)
    } catch {
      XCTAssertEqual(error as? ApplePasswordsClient.Failure, expected, file: file, line: line)
    }
  }
}

/// Apple's Passwords helper, as far as Dew's client sees it, written from the helper's side.
private final class FakeAppleHelper: ApplePasswordsTransport, @unchecked Sendable {
  private let lock = NSLock()
  private let code: String
  private let logins: [String: [[String: Any]]]
  var forgeHAMK = false
  /// Replies under another TID, with another key, or with this status instead of the real one.
  var replyTID: String?
  var replyKey: Data?
  var status: Int?
  private(set) var sessionKey: Data?
  private var tid = "", salt = Data(), b = BigUInt(), B = BigUInt(), v = BigUInt(), A = BigUInt()

  private let N = BigUInt("""
    FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B\
    302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE6\
    49286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D\
    670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718\
    3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7D\
    B3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C\
    BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF
    """, radix: 16)!
  private let g = BigUInt(5)

  init(code: String, logins: [String: [[String: Any]]] = [:]) {
    self.code = code
    self.logins = logins
  }

  private func H(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
  private func pad(_ n: BigUInt) -> Data { let d = n.serialize(); return Data(count: 384 - d.count) + d }

  func send(_ message: Data, replies: Set<Int>) async throws -> Data {
    try lock.withLock { try answer(JSONSerialization.jsonObject(with: message) as! [String: Any]) }
  }

  private func answer(_ m: [String: Any]) throws -> Data {
    let cmd = m["cmd"] as! Int
    switch cmd {
    case 14:
      return try json(["cmd": 14, "payload": ["canFillOneTimeCodes": true, "shouldUseBase64": true,
                                              "operatingSystem": ["majorVersion": 27, "minorVersion": 2, "name": "macOS"]]])
    case 2:
      let msg = m["msg"] as! [String: Any]
      let pake = try JSONSerialization.jsonObject(with: Data(base64Encoded: msg["PAKE"] as! String)!) as! [String: Any]
      return try pake["MSG"] as! Int == 0 ? offer(pake) : check(pake)
    default:
      let payload = try JSONSerialization.jsonObject(with: Data((m["payload"] as! String).utf8)) as! [String: Any]
      let smsg = payload["SMSG"] as! [String: Any]
      let sealed = Data(base64Encoded: smsg["SDATA"] as! String)!
      // Requests: ciphertext, tag, then the IV.
      let iv = sealed.suffix(16), body = sealed.dropLast(16)
      let key = SymmetricKey(data: sessionKey!.prefix(16))
      let plain = try AES.GCM.open(.init(nonce: .init(data: iv), ciphertext: body.dropLast(16), tag: body.suffix(16)), using: key)
      let request = try JSONSerialization.jsonObject(with: plain) as! [String: Any]
      var reply: [String: Any] = ["STATUS": 0]
      let site = logins[request["URL"] as! String] ?? []
      if site.isEmpty { reply["STATUS"] = 3 }
      for (i, entry) in site.enumerated() {
        var e = entry
        if cmd == 4 { e["PWD"] = nil }
        if cmd == 5, e["USR"] as? String != request["USR"] as? String { continue }
        reply["Entry_\(i)"] = e
      }
      if let status { reply["STATUS"] = status }
      // Replies: the IV, then ciphertext and tag.
      let replyIV = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
      let box = try AES.GCM.seal(try json(reply), using: SymmetricKey(data: (replyKey ?? sessionKey!).prefix(16)),
                                 nonce: .init(data: replyIV))
      let out = replyIV + box.ciphertext + box.tag
      let smsgOut = try json(["TID": replyTID ?? tid, "SDATA": out.base64EncodedString()])
      return try json(["cmd": cmd, "payload": String(decoding: try json(["QID": "x", "SMSG": String(decoding: smsgOut, as: UTF8.self)]), as: UTF8.self)])
    }
  }

  /// MSG 0 → MSG 1: B and the salt, and macOS would show the code.
  private func offer(_ pake: [String: Any]) throws -> Data {
    tid = pake["TID"] as! String
    A = BigUInt(Data(base64Encoded: pake["A"] as! String)!)
    salt = Data((0..<16).map { _ in UInt8.random(in: 1...255) })
    let x = BigUInt(H(salt + H(Data("\(tid):\(code)".utf8))))
    v = g.power(x, modulus: N)
    b = BigUInt(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
    let k = BigUInt(H(N.serialize() + pad(g)))
    B = (k * v + g.power(b, modulus: N)) % N
    return try pakeReply(["TID": tid, "MSG": 1, "B": B.serialize().base64EncodedString(),
                          "s": salt.base64EncodedString(), "PROTO": 1, "VER": "1.0"])
  }

  /// MSG 2 → MSG 3: the helper's own M from the verifier; HAMK when they match, error 1 when not.
  private func check(_ pake: [String: Any]) throws -> Data {
    let u = BigUInt(H(pad(A) + pad(B)))
    let S = (A * v.power(u, modulus: N)).power(b, modulus: N)
    let K = BigUInt(H(S.serialize())).serialize()
    let xor = Data(zip(H(N.serialize()), H(pad(g))).map { $0 ^ $1 })
    let M = H(xor + H(Data(tid.utf8)) + BigUInt(salt).serialize() + A.serialize() + B.serialize() + K)
    guard Data(base64Encoded: pake["M"] as! String) == M else { return try pakeReply(["TID": tid, "MSG": 3, "ErrCode": 1]) }
    sessionKey = K
    let hamk = forgeHAMK ? Data(repeating: 0, count: 32) : H(A.serialize() + M + K)
    return try pakeReply(["TID": tid, "MSG": 3, "HAMK": hamk.base64EncodedString()])
  }

  private func pakeReply(_ pake: [String: Any]) throws -> Data {
    try json(["cmd": 2, "payload": ["QID": "m", "PAKE": try json(pake).base64EncodedString()]])
  }

  private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
}
