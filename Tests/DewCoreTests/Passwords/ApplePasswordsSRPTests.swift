import XCTest
@testable import DewCore

/// Apple Passwords' pairing math: RFC 5054's own test vectors (appendix B: the 1024-bit group, SHA-1), and the helper's
/// form (the 3072-bit group, g = 5, SHA-256, its M and HAMK) against values a separate implementation computed, with the
/// helper's side worked out from the verifier so both sides' keys agree.
final class ApplePasswordsSRPTests: XCTestCase {
  private func hex(_ s: String) -> Data {
    let digits = Array(s.filter { !$0.isWhitespace })
    return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! })
  }

  func testRFC5054Vectors() throws {
    let srp = ApplePasswordsSRP(group: .rfc5054_1024, hash: .sha1, username: "alice",
                                secret: hex("60975527 035CF2AD 1989806F 0407210B C81EDC04 E2762A56 AFD529DD DA2D4393"))
    XCTAssertEqual(srp.publicKey, hex("""
      61D5E490 F6F1B795 47B0704C 436F523D D0E560F0 C64115BB 72557EC4 4352E890 3211C046 92272D8B 2D1A5358 A2CF1B6E
      0BFCF99F 921530EC 8E393561 79EAE45E 42BA92AE ACED8251 71E1E8B9 AF6D9C03 E1327F44 BE087EF0 6530E69F 66615261
      EEF54073 CA11CF58 58F0EDFD FE15EFEA B349EF5D 76988A36 72FAC47B 0769447B
      """), "A")
    let steps = try srp.steps(code: "password123", salt: hex("BEB25379 D1A8581E B5A72767 3A2441EE"), serverPublicKey: hex("""
      BD0C6151 2C692C0C B6D041FA 01BB152D 4916A1E7 7AF46AE1 05393011 BAF38964 DC46A067 0DD125B9 5A981652 236F99D9
      B681CBF8 7837EC99 6C6DA044 53728610 D0C6DDB5 8B318885 D7D82C7F 8DEB75CE 7BD4FBAA 37089E6F 9C6059F3 88838E7A
      00030B33 1EB76840 910440B1 B27AAEAE EB4012B7 D7665238 A8E3FB00 4B117B58
      """))
    XCTAssertEqual(steps.k, hex("7556AA04 5AEF2CDD 07ABAF0F 665C3E81 8913186F"), "k")
    XCTAssertEqual(steps.x, hex("94B7555A ABE9127C C58CCF49 93DB6CF8 4D16C124"), "x")
    XCTAssertEqual(steps.u, hex("CE38B959 3487DA98 554ED47D 70A7AE5F 462EF019"), "u")
    XCTAssertEqual(steps.S, hex("""
      B0DC82BA BCF30674 AE450C02 87745E79 90A3381F 63B387AA F271A10D 233861E3 59B48220 F7C4693C 9AE12B0A 6F67809F
      0876E2D0 13800D6C 41BB59B6 D5979B5C 00A172B4 A2A5903A 0BDCAF8A 709585EB 2AFAFA8F 3499B200 210DCC1F 10EB3394
      3CD67FC8 8A2F39A4 BE5BEC4E C0A3212D C346D7E4 74B29EDE 8A469FFE CA686E5A
      """), "the premaster secret")
  }

  /// The helper's form: its group and hash, M with g padded, HAMK = H(A | M | K).
  func testTheHelpersForm() throws {
    let srp = ApplePasswordsSRP(group: .rfc5054_3072, hash: .sha256,
                                username: String(decoding: hex("41414543417751464267634943516f4c4441304f44773d3d"), as: UTF8.self),
                                secret: hex("4770bd04600470ea95fe0bb7f5f4d45f98db464e9c72aea26907631174782666"))
    XCTAssertEqual(srp.publicKey, hex("bc700ae6e201625bd92b3eb575be0b1eaa686afeb1a5f8e94747dc5fd2cd6340fe881d6774ac7c65920923b2201e1f8b32216d90611231f90143689d6cae109ebb80c173d8327231c6ac36570901996d97113742be5476377ee38cb42c844104120f94a764c7a4a45dd34538bccf5ac74d21ef259532f4989559110dc713cc54e76eee7ef3775c5d19005bc32942c8ccbbc30c7c9cee0aa0c7aab3adf2c3e5a38efc7a68b72db7034b0d4dd4a7e5de9287adb7031e055643045cfd008c7502b7c396fa69c89f7a3845aadd28c37b9ba0ec5898eed787f4b7a3ee66e8da9d041f14921ac0e65575292080273f3a3e33013a9483a89ecb7bb0f8fb4d6dcac4430a463616e07b4cd67670c49402bb7d5f34fbfef5a06dfed5aacef031d1667d338d7a494c1ab383baf257914b9cc3c0a00758dd2d3be10052a026b48ed043c251ff13ea62a3da32ea0d94b210a9b8780557913bb18b06c058de4badc1e820b3e9dca4d1ad78cad583bef92f869eb5fdf1d08f4578e4421bd1caedb0612939f7be9e"), "A")
    let proof = try srp.proof(code: "123456", salt: hex("0f1e2d3c4b5a69788796a5b4c3d2e1f0"), serverPublicKey: hex("a281ae94b5f37e0f4dd70213cdb5bd565b844970a2627fe01277ebcf67328ee59a1b158abd89019a611d7913cbbe9ab30044276f0a241838ca560eabf688a3cd0f9cb87ee42ce99eaee50a12909b684c77c38607076401be10b3ab3424caf6da988085e1ef1defa7dbb242c926fb76cdc1c1f398edd7040e1696dbd5a8e34cb0efd338dc46e5a41667434aadb0c797feea2dac821e9be65be3c6c085e86d11ad75a0dd90829dcd479c62cd98c6089babddb0a8bef6cd0cd9413ed379124b26f88b433311090a27130ac88397f898b2f26e6b1e9419ce900fa5a49734590b00a520fb570d730329f9b77e2abd15a64617c54f145bc5ac49f5e5df6b3e7ecdc98c576318949cdc5014e9e10b738847411d94279f328cdf42bbf65be242e7fb6837254e7ac531ed299d76ec6cb358c8ce3b9fabe8ab1cee3bae622d521341da0e3a2c880bfcc0b22609211c97f3450d2fd4a02806e246759620c137a0293ba09f7196c50e4e36e0ba411b17bfbcc46bc601b3b7c5fbb2a704c38adefb27125afbe9"))
    XCTAssertEqual(proof.sessionKey, hex("ae9dfdb9c3b972330b2deef24d1fd7c3fd15553ba7772373b97b70125f200dae"), "K")
    XCTAssertEqual(proof.clientProof, hex("27ec3a50b92a9c8be8c449fe0120dc507693acb2a972638c29c514946b9d2db6"), "M")
    XCTAssertEqual(proof.expectedServerProof, hex("8b3d424ea26ca98247ceff275789966688d09337d4809e82f646603bb4a0398e"), "HAMK")
    let wrong = try srp.proof(code: "123457", salt: hex("0f1e2d3c4b5a69788796a5b4c3d2e1f0"), serverPublicKey: hex("a281ae94b5f37e0f4dd70213cdb5bd565b844970a2627fe01277ebcf67328ee59a1b158abd89019a611d7913cbbe9ab30044276f0a241838ca560eabf688a3cd0f9cb87ee42ce99eaee50a12909b684c77c38607076401be10b3ab3424caf6da988085e1ef1defa7dbb242c926fb76cdc1c1f398edd7040e1696dbd5a8e34cb0efd338dc46e5a41667434aadb0c797feea2dac821e9be65be3c6c085e86d11ad75a0dd90829dcd479c62cd98c6089babddb0a8bef6cd0cd9413ed379124b26f88b433311090a27130ac88397f898b2f26e6b1e9419ce900fa5a49734590b00a520fb570d730329f9b77e2abd15a64617c54f145bc5ac49f5e5df6b3e7ecdc98c576318949cdc5014e9e10b738847411d94279f328cdf42bbf65be242e7fb6837254e7ac531ed299d76ec6cb358c8ce3b9fabe8ab1cee3bae622d521341da0e3a2c880bfcc0b22609211c97f3450d2fd4a02806e246759620c137a0293ba09f7196c50e4e36e0ba411b17bfbcc46bc601b3b7c5fbb2a704c38adefb27125afbe9"))
    XCTAssertNotEqual(wrong.clientProof, proof.clientProof, "another code, another M")
  }

  func testABadServerKeyStopsPairing() {
    let srp = ApplePasswordsSRP.start()
    XCTAssertLessThanOrEqual(srp.publicKey.count, 384, "A is under N")
    XCTAssertThrowsError(try srp.proof(code: "123456", salt: Data([1]), serverPublicKey: Data([0]))) {
      XCTAssertEqual($0 as? ApplePasswordsSRP.Failure, .badServerKey)
    }
  }
}
