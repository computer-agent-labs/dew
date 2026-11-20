import Foundation

/// A language offered for translation: name, search keywords, flag.
public struct TranslationLanguage: Hashable, Sendable {
  public let name: String
  public let keywords: String
  public let icon: String

  public init(name: String, keywords: String, icon: String) {
    self.name = name
    self.keywords = keywords
    self.icon = icon
  }

  /// The default preferred language: the system language's English name, "English" → "English (US)".
  public static func defaultPreferred(languageCode: String? = Locale.current.language.languageCode?.identifier) -> String {
    let language = languageCode.flatMap { Locale(identifier: "en").localizedString(forIdentifier: $0) } ?? "English"
    return language == "English" ? "English (US)" : language
  }

  /// Settings › AI's "Translate into" choices: the list, then the language in use when it isn't on it (one typed in the
  /// translator, or the Mac's own language under another name), so the menu shows it checked rather than nothing.
  public static func settingsChoices(current: String) -> [TranslationLanguage] {
    guard !current.isEmpty, !all.contains(where: { $0.name == current }) else { return all }
    return all + [TranslationLanguage(name: current, keywords: "", icon: "🌐")]
  }

  /// Preferences › Advanced "Preferred Language" choices (old order).
  public static let all: [TranslationLanguage] = [
    TranslationLanguage(name: "Afrikaans", keywords: "south african af", icon: "🇿🇦"),
    TranslationLanguage(name: "Albanian", keywords: "shqip shqipëri", icon: "🇦🇱"),
    TranslationLanguage(name: "Arabic", keywords: "arabic ar saudi egyptian", icon: "🇸🇦"),
    TranslationLanguage(name: "Armenian", keywords: "armenian hayastan", icon: "🇦🇲"),
    TranslationLanguage(name: "Azerbaijani", keywords: "azerbaijani azərbaycan", icon: "🇦🇿"),
    TranslationLanguage(name: "Basque", keywords: "euskara basque country", icon: "🇪🇸"),
    TranslationLanguage(name: "Belarusian", keywords: "belarusian беларусь", icon: "🇧🇾"),
    TranslationLanguage(name: "Bengali", keywords: "bengali bangladesh", icon: "🇧🇩"),
    TranslationLanguage(name: "Bihari", keywords: "bihari bih", icon: "🇮🇳"),
    TranslationLanguage(name: "Bulgarian", keywords: "bulgarian българия", icon: "🇧🇬"),
    TranslationLanguage(name: "Catalan", keywords: "catalan català", icon: "🇪🇸"),
    TranslationLanguage(name: "Cebuano", keywords: "cebuano visayan", icon: "🇵🇭"),
    TranslationLanguage(name: "Croatian", keywords: "croatian hrvatski", icon: "🇭🇷"),
    TranslationLanguage(name: "Czech", keywords: "czech český", icon: "🇨🇿"),
    TranslationLanguage(name: "Chinese", keywords: "chinese zh cn mandarin", icon: "🇨🇳"),
    TranslationLanguage(name: "Chinese (Traditional)", keywords: "chinese traditional taiwan", icon: "🇹🇼"),
    TranslationLanguage(name: "Danish", keywords: "danish dansk", icon: "🇩🇰"),
    TranslationLanguage(name: "Dhivehi", keywords: "dhivehi maldivian", icon: "🇲🇻"),
    TranslationLanguage(name: "Dutch", keywords: "dutch nederlands", icon: "🇳🇱"),
    TranslationLanguage(name: "English (UK)", keywords: "english en gb british", icon: "🇬🇧"),
    TranslationLanguage(name: "English (US)", keywords: "english en us american", icon: "🇺🇸"),
    TranslationLanguage(name: "Estonian", keywords: "estonian eesti", icon: "🇪🇪"),
    TranslationLanguage(name: "Finnish", keywords: "finnish suomi", icon: "🇫🇮"),
    TranslationLanguage(name: "French", keywords: "french français", icon: "🇫🇷"),
    TranslationLanguage(name: "Galician", keywords: "galician galego", icon: "🇪🇸"),
    TranslationLanguage(name: "Ganda", keywords: "ganda luganda", icon: "🇺🇬"),
    TranslationLanguage(name: "Georgian", keywords: "georgian ქართული", icon: "🇬🇪"),
    TranslationLanguage(name: "German", keywords: "german deutsch", icon: "🇩🇪"),
    TranslationLanguage(name: "Greek", keywords: "greek ελληνικά", icon: "🇬🇷"),
    TranslationLanguage(name: "Gujarati", keywords: "gujarati ગુજરાતી", icon: "🇮🇳"),
    TranslationLanguage(name: "Haitian Creole", keywords: "haitian creole kreyòl", icon: "🇭🇹"),
    TranslationLanguage(name: "Hebrew", keywords: "hebrew עברית", icon: "🇮🇱"),
    TranslationLanguage(name: "Hindi", keywords: "hindi हिंदी", icon: "🇮🇳"),
    TranslationLanguage(name: "Hmong", keywords: "hmong hmoob", icon: "🇨🇳"),
    TranslationLanguage(name: "Hungarian", keywords: "hungarian magyar", icon: "🇭🇺"),
    TranslationLanguage(name: "Icelandic", keywords: "icelandic íslenska", icon: "🇮🇸"),
    TranslationLanguage(name: "Indonesian", keywords: "indonesian bahasa", icon: "🇮🇩"),
    TranslationLanguage(name: "Inuktitut", keywords: "inuktitut ᐃᓄᒃᑎᑐᑦ", icon: "🇨🇦"),
    TranslationLanguage(name: "Irish", keywords: "irish gaeilge", icon: "🇮🇪"),
    TranslationLanguage(name: "Italian", keywords: "italian italiano", icon: "🇮🇹"),
    TranslationLanguage(name: "Javanese", keywords: "javanese basa jawa", icon: "🇮🇩"),
    TranslationLanguage(name: "Japanese", keywords: "japanese 日本語", icon: "🇯🇵"),
    TranslationLanguage(name: "Kannada", keywords: "kannada ಕನ್ನಡ", icon: "🇮🇳"),
    TranslationLanguage(name: "Khmer", keywords: "khmer ភាសាខ្មែរ", icon: "🇰🇭"),
    TranslationLanguage(name: "Kinyarwanda", keywords: "kinyarwanda rwanda", icon: "🇷🇼"),
    TranslationLanguage(name: "Korean", keywords: "korean 한국어", icon: "🇰🇷"),
    TranslationLanguage(name: "Laothian", keywords: "laothian lao", icon: "🇱🇦"),
    TranslationLanguage(name: "Latvian", keywords: "latvian latviešu", icon: "🇱🇻"),
    TranslationLanguage(name: "Limbu", keywords: "limbu ᤐᤠᤴᤒᤢᤰ", icon: "🇳🇵"),
    TranslationLanguage(name: "Lithuanian", keywords: "lithuanian lietuvių", icon: "🇱🇹"),
    TranslationLanguage(name: "Macedonian", keywords: "macedonian македонски", icon: "🇲🇰"),
    TranslationLanguage(name: "Malay", keywords: "malay bahasa melayu", icon: "🇲🇾"),
    TranslationLanguage(name: "Malayalam", keywords: "malayalam മലയാളം", icon: "🇮🇳"),
    TranslationLanguage(name: "Maltese", keywords: "maltese malti", icon: "🇲🇹"),
    TranslationLanguage(name: "Marathi", keywords: "marathi मराठी", icon: "🇮🇳"),
    TranslationLanguage(name: "Moroccan Darija", keywords: "arabic morocco darija algeria", icon: "🇲🇦"),
    TranslationLanguage(name: "Nepali", keywords: "nepali नेपाली", icon: "🇳🇵"),
    TranslationLanguage(name: "Norwegian", keywords: "norwegian norsk", icon: "🇳🇴"),
    TranslationLanguage(name: "Oriya", keywords: "oriya ଓଡ଼ିଆ", icon: "🇮🇳"),
    TranslationLanguage(name: "Persian", keywords: "persian farsi فارسی", icon: "🇮🇷"),
    TranslationLanguage(name: "Polish", keywords: "polish polski", icon: "🇵🇱"),
    TranslationLanguage(name: "Portuguese", keywords: "portuguese português", icon: "🇵🇹"),
    TranslationLanguage(name: "Punjabi", keywords: "punjabi ਪੰਜਾਬੀ", icon: "🇮🇳"),
    TranslationLanguage(name: "Romanian", keywords: "romanian română", icon: "🇷🇴"),
    TranslationLanguage(name: "Russian", keywords: "russian русский", icon: "🇷🇺"),
    TranslationLanguage(name: "Scots Gaelic", keywords: "scots gaelic gàidhlig", icon: "🏴󠁧󠁢󠁳󠁣󠁴󠁿"),
    TranslationLanguage(name: "Serbian", keywords: "serbian српски", icon: "🇷🇸"),
    TranslationLanguage(name: "Sinhalese", keywords: "sinhalese සිංහල", icon: "🇱🇰"),
    TranslationLanguage(name: "Slovak", keywords: "slovak slovenský", icon: "🇸🇰"),
    TranslationLanguage(name: "Slovenian", keywords: "slovenian slovenski", icon: "🇸🇮"),
    TranslationLanguage(name: "Spanish", keywords: "spanish español", icon: "🇪🇸"),
    TranslationLanguage(name: "Swahili", keywords: "swahili kiswahili", icon: "🇰🇪"),
    TranslationLanguage(name: "Swedish", keywords: "swedish svenska", icon: "🇸🇪"),
    TranslationLanguage(name: "Tagalog", keywords: "tagalog filipino", icon: "🇵🇭"),
    TranslationLanguage(name: "Tamil", keywords: "tamil தமிழ்", icon: "🇮🇳"),
    TranslationLanguage(name: "Telugu", keywords: "telugu తెలుగు", icon: "🇮🇳"),
    TranslationLanguage(name: "Thai", keywords: "thai ไทย", icon: "🇹🇭"),
    TranslationLanguage(name: "Turkish", keywords: "turkish türkçe", icon: "🇹🇷"),
    TranslationLanguage(name: "Ukrainian", keywords: "ukrainian українська", icon: "🇺🇦"),
    TranslationLanguage(name: "Urdu", keywords: "urdu اردو", icon: "🇵🇰"),
    TranslationLanguage(name: "Vietnamese", keywords: "vietnamese tiếng việt", icon: "🇻🇳"),
    TranslationLanguage(name: "Welsh", keywords: "welsh cymraeg", icon: "🏴󠁧󠁢󠁷󠁬󠁳󠁿"),
    TranslationLanguage(name: "Yiddish", keywords: "yiddish ייִדיש", icon: "🕎")
  ]
}
