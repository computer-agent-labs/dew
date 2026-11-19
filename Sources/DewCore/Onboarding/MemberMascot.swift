import CryptoKit
import Foundation

/// The mascot on the Welcome member card (a random one of 94 per person, raccoons and things from
/// the sky, each with a pet name). A pure function of the account's user id, so the same person always gets the same
/// one, on every Mac: SHA-256 of `"member-mascot-v3:" + id` (UTF-8), its first eight bytes read big-endian, modulo the
/// size of `all`. No id (signed out, an old profile without one) gets Nibbles, the raccoon with a cookie; never the
/// email or the name.
///
/// `all` is v3's list, in its order, and is frozen: reordering, removing or adding one would hand people a different
/// mascot. New art joins under a v4 with its own salt and list. (v1 and v2 never shipped.) Each key is an asset,
/// `mascot.<key>` in `DesignSystem.xcassets/Mascots`.
public enum MemberMascot {
  /// v3's mascots, in assignment order: each one's pet name (the card's line under the person's name) and what it
  /// shows (its accessibility words). Never reorder, add or remove.
  public static let all: [(key: String, name: String, description: String)] = [
    ("raccoon-cookie", "Nibbles", "Raccoon with a cookie"),
    ("ringed-planet", "Bonbon", "Ringed planet"),
    ("constellation", "Luna", "Constellation"),
    ("flying-saucer", "Hazel", "Flying saucer"),
    ("satellite", "Otto", "Satellite"),
    ("space-helmet", "Maple", "Space helmet"),
    ("little-earth", "Kiwi", "Little Earth"),
    ("eclipse", "Lulu", "Eclipse"),
    ("night-mountain", "Marbles", "Moon over a mountain"),
    ("raccoon-coffee", "Cedar", "Raccoon with a coffee"),
    ("raccoon-reading", "Vega", "Raccoon reading a book"),
    ("raccoon-guitar", "Jellybean", "Raccoon with a guitar"),
    ("raccoon-box", "Orbit", "Raccoon in a box"),
    ("raccoon-umbrella", "Wally", "Raccoon with an umbrella"),
    ("raccoon-skateboard", "Mochi", "Raccoon on a skateboard"),
    ("raccoon-sleepy", "Rascal", "Raccoon taking a nap"),
    ("raccoon-laptop", "Bean", "Raccoon on a laptop"),
    ("raccoon-balloon", "Fudge", "Raccoon with a balloon"),
    ("raccoon-astronaut", "Basil", "Raccoon astronaut"),
    ("raccoon-telescope", "Quill", "Raccoon stargazing"),
    ("raccoon-ice-cream", "Dumpling", "Raccoon with ice cream"),
    ("raccoon-pizza", "Clover", "Raccoon with pizza"),
    ("raccoon-headphones", "Ollie", "Raccoon with headphones"),
    ("raccoon-camera", "Marlow", "Raccoon with a camera"),
    ("raccoon-painting", "Bobbin", "Raccoon painting"),
    ("raccoon-gardening", "Atlas", "Raccoon gardening"),
    ("raccoon-fishing", "Puddle", "Raccoon fishing"),
    ("raccoon-lantern", "Cosmo", "Raccoon with a lantern"),
    ("raccoon-backpack", "Bingo", "Raccoon with a backpack"),
    ("raccoon-map", "Cricket", "Raccoon with a map"),
    ("raccoon-trash-lid", "Nova", "Raccoon with a lid"),
    ("raccoon-donut", "Tater", "Raccoon with a donut"),
    ("raccoon-tea", "Nimbus", "Raccoon with tea"),
    ("raccoon-marshmallow", "Doodle", "Raccoon toasting"),
    ("raccoon-kite", "Toffee", "Raccoon with a kite"),
    ("raccoon-paper-plane", "Clementine", "Raccoon with a paper plane"),
    ("raccoon-snowball", "Lumen", "Raccoon with a snowball"),
    ("raccoon-apple", "Pudding", "Raccoon with an apple"),
    ("raccoon-honey", "Tango", "Raccoon with honey"),
    ("raccoon-yarn", "Sesame", "Raccoon with yarn"),
    ("raccoon-gift", "Ferris", "Raccoon with a gift"),
    ("raccoon-cake", "Turnip", "Raccoon with cake"),
    ("raccoon-party", "Gizmo", "Raccoon party hat"),
    ("raccoon-crown", "Gus", "Raccoon with a crown"),
    ("raccoon-sunglasses", "Winnie", "Raccoon with sunglasses"),
    ("raccoon-bow-tie", "Juniper", "Raccoon in a bow tie"),
    ("raccoon-flower", "Rosie", "Raccoon with a flower"),
    ("raccoon-broom", "Olive", "Raccoon tidying"),
    ("raccoon-magnifier", "Pretzel", "Raccoon detective"),
    ("raccoon-pencil", "Truffle", "Raccoon with a pencil"),
    ("raccoon-books", "Wren", "Raccoon with books"),
    ("raccoon-bubble-tea", "Zephyr", "Raccoon with bubble tea"),
    ("raccoon-popcorn", "Sunny", "Raccoon with popcorn"),
    ("raccoon-taco", "Nugget", "Raccoon with a taco"),
    ("raccoon-noodles", "Socks", "Raccoon with noodles"),
    ("raccoon-sushi", "Crumpet", "Raccoon with sushi"),
    ("raccoon-dumpling", "Pepper", "Raccoon with a dumpling"),
    ("raccoon-burger", "Chester", "Raccoon with a burger"),
    ("raccoon-lollipop", "Taffy", "Raccoon with a lollipop"),
    ("raccoon-pumpkin", "Echo", "Raccoon with a pumpkin"),
    ("raccoon-leaves", "Waffles", "Raccoon in the leaves"),
    ("raccoon-mushroom", "Bubbles", "Raccoon with a mushroom"),
    ("raccoon-acorn", "Mabel", "Raccoon with an acorn"),
    ("raccoon-fish", "Ripley", "Raccoon with a fish"),
    ("raccoon-shell", "Bramble", "Raccoon with a shell"),
    ("raccoon-rubber-duck", "Remy", "Raccoon with a duck"),
    ("raccoon-bath", "Tilly", "Raccoon in a bath"),
    ("raccoon-scooter", "Ziggy", "Raccoon on a scooter"),
    ("raccoon-bike", "Scout", "Raccoon on a bike"),
    ("raccoon-cocoa", "Archie", "Raccoon with cocoa"),
    ("raccoon-wand", "Pumpkin", "Raccoon with a wand"),
    ("raccoon-dice", "Sprout", "Raccoon with dice"),
    ("raccoon-controller", "Mango", "Raccoon gaming"),
    ("raccoon-heart", "Pippin", "Raccoon with a heart"),
    ("raccoon-letter", "Pixel", "Raccoon with a letter"),
    ("raccoon-key", "Sage", "Raccoon with a key"),
    ("raccoon-lightbulb", "Poppy", "Raccoon with an idea"),
    ("raccoon-clock", "Noodle", "Raccoon with a clock"),
    ("raccoon-trophy", "Dot", "Raccoon with a trophy"),
    ("raccoon-medal", "Sorrel", "Raccoon with a medal"),
    ("raccoon-scarf", "Biscuit", "Raccoon in a scarf"),
    ("raccoon-watermelon", "Fennel", "Raccoon with watermelon"),
    ("raccoon-banana", "Fig", "Raccoon with a banana"),
    ("raccoon-bread", "Peanut", "Raccoon with bread"),
    ("raccoon-cheese", "Tumble", "Raccoon with cheese"),
    ("raccoon-candle", "Bodhi", "Raccoon with a candle"),
    ("raccoon-moon", "Barnaby", "Raccoon with the moon"),
    ("raccoon-star", "Muffin", "Raccoon with a star"),
    ("raccoon-plant", "Pip", "Raccoon with a plant"),
    ("red-planet", "Pickles", "Red planet"),
    ("crescent-star", "Tofu", "Crescent and star"),
    ("galaxy", "Nacho", "Galaxy"),
    ("meteor", "Pebble", "Meteor"),
    ("orbits", "Pogo", "Little solar system"),
  ]

  /// The keys of `all`, in its order.
  public static let keys: [String] = all.map(\.key)

  /// The fallback, and the first key ("Nibbles").
  public static let fallback = "raccoon-cookie"

  /// The key for `userID`.
  public static func key(for userID: String?) -> String {
    guard let userID, !userID.isEmpty else { return fallback }
    let digest = SHA256.hash(data: Data("member-mascot-v3:\(userID)".utf8))
    let value = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    return keys[Int(value % UInt64(keys.count))]
  }

  /// The pet name for `key` ("Nibbles"); the key itself for one not in the list.
  public static func name(_ key: String) -> String { all.first { $0.key == key }?.name ?? key }

  /// The image's accessibility words for `key`: its name, then what it shows ("Nibbles, raccoon with a cookie").
  public static func accessibilityLabel(_ key: String) -> String {
    guard let mascot = all.first(where: { $0.key == key }) else { return key }
    return "\(mascot.name), \(mascot.description.prefix(1).lowercased())\(mascot.description.dropFirst())"
  }

  /// What `key` shows, lowercased, with its article, for a sentence: "a raccoon with a cookie", "an eclipse". The key
  /// itself for one not in the list.
  public static func whatItIs(_ key: String) -> String {
    guard let mascot = all.first(where: { $0.key == key }) else { return key }
    let words = "\(mascot.description.prefix(1).lowercased())\(mascot.description.dropFirst())"
    return ("aeiou".contains(words.prefix(1)) ? "an " : "a ") + words
  }

  /// The asset name for `key` (`mascot.raccoon-cookie`).
  public static func assetName(_ key: String) -> String { "mascot.\(key)" }
}
