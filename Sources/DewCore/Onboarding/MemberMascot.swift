import CryptoKit
import Foundation

/// The mascot on the Welcome member card (a random one of 100 per person). A pure function of the
/// account's user id, so the same person always gets the same one, on every Mac: SHA-256 of `"member-mascot-v1:" + id`
/// (UTF-8), its first eight bytes read big-endian, modulo the size of `keys`. No id (signed out, an old profile without
/// one) gets the raccoon; never the email or the name.
///
/// `keys` is v1's list, in its order, and is frozen: reordering, removing or adding a key would hand people a different
/// mascot. New art joins under a v2 with its own salt and list. Each key is an asset, `mascot.<key>` in
/// `DesignSystem.xcassets/Mascots`.
public enum MemberMascot {
  /// v1's mascots, in assignment order. Never edit.
  public static let keys: [String] = [
    "raccoon", "otter", "snail", "cat-box", "frog-leaf", "fox-tea", "owl-book", "penguin-letter", "hedgehog-apple",
    "bear-honey", "bunny-carrot", "mouse-cheese", "squirrel-acorn", "panda-bamboo", "koala-branch", "sloth-hang",
    "duck-boots", "chick-egg", "pig-balloon", "cow-milk", "sheep-yarn", "goat-bell", "dog-ball", "dog-bone",
    "cat-yarn", "cat-fish", "lion-crown", "tiger-donut", "elephant-peanut", "giraffe-scarf", "zebra-headphones",
    "monkey-banana", "hippo-bath", "crocodile-toothbrush", "turtle-skateboard", "crab-shell", "octopus-cups",
    "whale-spout", "fish-bubbles", "seal-ball", "pufferfish-party", "jellyfish-umbrella", "bee-flower",
    "ladybug-leaf", "butterfly-note", "ant-crumb", "caterpillar-apple", "bat-moon", "parrot-cracker",
    "flamingo-drink", "toucan-fruit", "pigeon-bread", "chicken-basket", "swan-crown", "dino-cake",
    "dragon-marshmallow", "unicorn-cone", "axolotl-bubble", "alpaca-sweater", "capybara-orange", "red-panda-dumpling",
    "beaver-log", "mole-glasses", "badger-lamp", "deer-mushroom", "wolf-guitar", "seahorse-shell", "walrus-tea",
    "polar-bear-snowball", "fox-sleep", "raccoon-trash-lid", "cat-laptop", "ringed-planet", "moon-lantern", "comet",
    "sun-sunglasses", "star-shooting", "cloud-rain", "rainbow", "constellation", "rocket", "ufo", "satellite",
    "telescope", "astronaut-helmet", "earth", "eclipse", "snowflake", "lightning", "aurora-mountain", "teapot",
    "boot-flower", "matchbox-candle", "paper-plane", "hot-air-balloon", "umbrella", "cactus-pot", "lighthouse",
    "kite", "coffee-cup",
  ]

  /// The fallback, and the first key.
  public static let raccoon = "raccoon"

  /// The key for `userID`.
  public static func key(for userID: String?) -> String {
    guard let userID, !userID.isEmpty else { return raccoon }
    let digest = SHA256.hash(data: Data("member-mascot-v1:\(userID)".utf8))
    let value = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    return keys[Int(value % UInt64(keys.count))]
  }

  /// The asset name for `key` (`mascot.raccoon`).
  public static func assetName(_ key: String) -> String { "mascot.\(key)" }
}
