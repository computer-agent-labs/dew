import CryptoKit
import Foundation

/// The mascot on the Welcome member card (a random one of 100 per person, raccoons and things from
/// the sky). A pure function of the account's user id, so the same person always gets the same one, on every Mac:
/// SHA-256 of `"member-mascot-v2:" + id` (UTF-8), its first eight bytes read big-endian, modulo the size of `all`. No
/// id (signed out, an old profile without one) gets the raccoon with a cookie; never the email or the name.
///
/// `all` is v2's list, in its order, and is frozen: reordering, removing or adding one would hand people a different
/// mascot. New art joins under a v3 with its own salt and list. (v1, 100 animals and things, never shipped.) Each key
/// is an asset, `mascot.<key>` in `DesignSystem.xcassets/Mascots`.
public enum MemberMascot {
  /// v2's mascots, in assignment order, with the words the card shows under the name. Never reorder, add or remove.
  public static let all: [(key: String, name: String)] = [
    ("raccoon-cookie", "Raccoon with a cookie"),
    ("ringed-planet", "Ringed planet"),
    ("moon-lantern", "Moon with a lantern"),
    ("comet", "Comet"),
    ("shooting-star", "Shooting star"),
    ("constellation", "Constellation"),
    ("rocket", "Rocket"),
    ("flying-saucer", "Flying saucer"),
    ("satellite", "Satellite"),
    ("telescope", "Telescope"),
    ("space-helmet", "Space helmet"),
    ("little-earth", "Little Earth"),
    ("eclipse", "Eclipse"),
    ("night-mountain", "Moon over a mountain"),
    ("raccoon-coffee", "Raccoon with a coffee"),
    ("raccoon-reading", "Raccoon reading a book"),
    ("raccoon-guitar", "Raccoon with a guitar"),
    ("raccoon-box", "Raccoon in a box"),
    ("raccoon-umbrella", "Raccoon with an umbrella"),
    ("raccoon-skateboard", "Raccoon on a skateboard"),
    ("raccoon-sleepy", "Raccoon taking a nap"),
    ("raccoon-laptop", "Raccoon on a laptop"),
    ("raccoon-balloon", "Raccoon with a balloon"),
    ("raccoon-astronaut", "Raccoon astronaut"),
    ("raccoon-telescope", "Raccoon stargazing"),
    ("raccoon-ice-cream", "Raccoon with ice cream"),
    ("raccoon-pizza", "Raccoon with pizza"),
    ("raccoon-headphones", "Raccoon with headphones"),
    ("raccoon-camera", "Raccoon with a camera"),
    ("raccoon-painting", "Raccoon painting"),
    ("raccoon-gardening", "Raccoon gardening"),
    ("raccoon-fishing", "Raccoon fishing"),
    ("raccoon-lantern", "Raccoon with a lantern"),
    ("raccoon-backpack", "Raccoon with a backpack"),
    ("raccoon-map", "Raccoon with a map"),
    ("raccoon-trash-lid", "Raccoon with a lid"),
    ("raccoon-donut", "Raccoon with a donut"),
    ("raccoon-tea", "Raccoon with tea"),
    ("raccoon-marshmallow", "Raccoon toasting"),
    ("raccoon-kite", "Raccoon with a kite"),
    ("raccoon-paper-plane", "Raccoon with a paper plane"),
    ("raccoon-snowball", "Raccoon with a snowball"),
    ("raccoon-apple", "Raccoon with an apple"),
    ("raccoon-honey", "Raccoon with honey"),
    ("raccoon-yarn", "Raccoon with yarn"),
    ("raccoon-gift", "Raccoon with a gift"),
    ("raccoon-cake", "Raccoon with cake"),
    ("raccoon-party", "Raccoon party hat"),
    ("raccoon-crown", "Raccoon with a crown"),
    ("raccoon-sunglasses", "Raccoon with sunglasses"),
    ("raccoon-bow-tie", "Raccoon in a bow tie"),
    ("raccoon-flower", "Raccoon with a flower"),
    ("raccoon-broom", "Raccoon tidying"),
    ("raccoon-magnifier", "Raccoon detective"),
    ("raccoon-pencil", "Raccoon with a pencil"),
    ("raccoon-books", "Raccoon with books"),
    ("raccoon-bubble-tea", "Raccoon with bubble tea"),
    ("raccoon-popcorn", "Raccoon with popcorn"),
    ("raccoon-taco", "Raccoon with a taco"),
    ("raccoon-noodles", "Raccoon with noodles"),
    ("raccoon-sushi", "Raccoon with sushi"),
    ("raccoon-dumpling", "Raccoon with a dumpling"),
    ("raccoon-burger", "Raccoon with a burger"),
    ("raccoon-lollipop", "Raccoon with a lollipop"),
    ("raccoon-pumpkin", "Raccoon with a pumpkin"),
    ("raccoon-leaves", "Raccoon in the leaves"),
    ("raccoon-mushroom", "Raccoon with a mushroom"),
    ("raccoon-acorn", "Raccoon with an acorn"),
    ("raccoon-fish", "Raccoon with a fish"),
    ("raccoon-shell", "Raccoon with a shell"),
    ("raccoon-rubber-duck", "Raccoon with a duck"),
    ("raccoon-bath", "Raccoon in a bath"),
    ("raccoon-scooter", "Raccoon on a scooter"),
    ("raccoon-bike", "Raccoon on a bike"),
    ("raccoon-cocoa", "Raccoon with cocoa"),
    ("raccoon-wand", "Raccoon with a wand"),
    ("raccoon-dice", "Raccoon with dice"),
    ("raccoon-controller", "Raccoon gaming"),
    ("raccoon-heart", "Raccoon with a heart"),
    ("raccoon-letter", "Raccoon with a letter"),
    ("raccoon-key", "Raccoon with a key"),
    ("raccoon-lightbulb", "Raccoon with an idea"),
    ("raccoon-clock", "Raccoon with a clock"),
    ("raccoon-trophy", "Raccoon with a trophy"),
    ("raccoon-medal", "Raccoon with a medal"),
    ("raccoon-scarf", "Raccoon in a scarf"),
    ("raccoon-watermelon", "Raccoon with watermelon"),
    ("raccoon-banana", "Raccoon with a banana"),
    ("raccoon-bread", "Raccoon with bread"),
    ("raccoon-cheese", "Raccoon with cheese"),
    ("raccoon-candle", "Raccoon with a candle"),
    ("raccoon-moon", "Raccoon with the moon"),
    ("raccoon-star", "Raccoon with a star"),
    ("raccoon-plant", "Raccoon with a plant"),
    ("sun", "Sun"),
    ("red-planet", "Red planet"),
    ("crescent-star", "Crescent and star"),
    ("galaxy", "Galaxy"),
    ("meteor", "Meteor"),
    ("orbits", "Little solar system"),
  ]

  /// The keys of `all`, in its order.
  public static let keys: [String] = all.map(\.key)

  /// The fallback, and the first key.
  public static let fallback = "raccoon-cookie"

  /// The key for `userID`.
  public static func key(for userID: String?) -> String {
    guard let userID, !userID.isEmpty else { return fallback }
    let digest = SHA256.hash(data: Data("member-mascot-v2:\(userID)".utf8))
    let value = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    return keys[Int(value % UInt64(keys.count))]
  }

  /// The words for `key` ("Raccoon with a coffee"); the key itself for one not in the list.
  public static func name(_ key: String) -> String { all.first { $0.key == key }?.name ?? key }

  /// The asset name for `key` (`mascot.raccoon-cookie`).
  public static func assetName(_ key: String) -> String { "mascot.\(key)" }
}
