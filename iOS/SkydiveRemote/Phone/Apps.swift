import Foundation

/// Names people use for apps. The helper needs the identifier, and iOS does not let one app list the others.
enum Apps {
    private static let known: [(String, [String])] = [
        ("com.apple.Preferences", ["Settings"]), ("com.apple.mobilesafari", ["Safari"]), ("com.apple.MobileSMS", ["Messages", "iMessage"]),
        ("com.apple.mobilemail", ["Mail"]), ("com.apple.mobilenotes", ["Notes"]), ("com.apple.mobilecal", ["Calendar"]),
        ("com.apple.reminders", ["Reminders"]), ("com.apple.mobileslideshow", ["Photos"]), ("com.apple.camera", ["Camera"]),
        ("com.apple.mobiletimer", ["Clock"]), ("com.apple.Maps", ["Maps", "Apple Maps"]), ("com.apple.Music", ["Music", "Apple Music"]),
        ("com.apple.weather", ["Weather"]), ("com.apple.AppStore", ["App Store"]), ("com.apple.calculator", ["Calculator"]),
        ("com.apple.MobileAddressBook", ["Contacts"]), ("com.apple.mobilephone", ["Phone"]), ("com.apple.facetime", ["FaceTime"]),
        ("com.apple.DocumentsApp", ["Files"]), ("com.apple.podcasts", ["Podcasts"]), ("com.apple.iBooks", ["Books"]),
        ("com.apple.news", ["News"]), ("com.apple.stocks", ["Stocks"]), ("com.apple.Translate", ["Translate"]),
        ("com.apple.VoiceMemos", ["Voice Memos"]), ("com.apple.shortcuts", ["Shortcuts"]), ("com.apple.Home", ["Home"]),
        ("com.apple.findmy", ["Find My"]), ("com.apple.Health", ["Health"]), ("com.apple.Fitness", ["Fitness"]),
        ("com.apple.Passbook", ["Wallet"]), ("com.apple.Passwords", ["Passwords"]), ("com.apple.tv", ["TV", "Apple TV"]),
        ("com.apple.freeform", ["Freeform"]), ("com.apple.journal", ["Journal"]), ("com.apple.TestFlight", ["TestFlight"]),
        ("com.google.Gmail", ["Gmail"]), ("com.google.Maps", ["Google Maps"]), ("com.google.ios.youtube", ["YouTube"]),
        ("com.google.chrome.ios", ["Chrome", "Google Chrome"]), ("com.google.GoogleMobile", ["Google"]), ("com.google.calendar", ["Google Calendar"]),
        ("com.google.Drive", ["Google Drive"]), ("net.whatsapp.WhatsApp", ["WhatsApp"]), ("com.burbn.instagram", ["Instagram"]),
        ("com.burbn.barcelona", ["Threads"]), ("com.facebook.Facebook", ["Facebook"]), ("com.facebook.Messenger", ["Messenger"]),
        ("com.spotify.client", ["Spotify"]), ("com.netflix.Netflix", ["Netflix"]), ("com.ubercab.UberClient", ["Uber"]),
        ("com.zimride.instant", ["Lyft"]), ("com.tinyspeck.chatlyio", ["Slack"]), ("com.microsoft.skype.teams", ["Teams", "Microsoft Teams"]),
        ("com.microsoft.Office.Outlook", ["Outlook"]), ("us.zoom.videomeetings", ["Zoom"]), ("com.toyopagroup.picaboo", ["Snapchat"]),
        ("com.zhiliaoapp.musically", ["TikTok"]), ("com.atebits.Tweetie2", ["X", "Twitter"]), ("com.reddit.Reddit", ["Reddit"]),
        ("ph.telegra.Telegraph", ["Telegram"]), ("com.hammerandchisel.discord", ["Discord"]), ("com.linkedin.LinkedIn", ["LinkedIn"]),
        ("com.amazon.Amazon", ["Amazon"]), ("org.whispersystems.signal", ["Signal"]), ("com.airbnb.app", ["Airbnb"]), ("notion.id", ["Notion"]),
        ("com.yourcompany.PPClient", ["PayPal"]), ("net.kortina.labs.Venmo", ["Venmo"]), ("com.squareup.cash", ["Cash App"])
    ]

    static func bundle(named name: String, installed: [(bundle: String, name: String)] = []) -> String? {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = plain(name)
        guard !wanted.isEmpty else { return nil }
        return known.first { $0.1.contains { plain($0) == wanted } }?.0 ?? installed.first { plain($0.name) == wanted }?.bundle
    }
    /// A name we vouch for, or the bare identifier. Never a name the app gave itself.
    static func name(_ bundle: String) -> String { known.first { $0.0 == bundle }?.1[0] ?? bundle }

    /// Money, passwords, sign-in codes and health. Off until switched on in Settings.
    static func isSensitive(_ bundle: String) -> Bool {
        if ["com.apple.Passbook", "com.apple.Passwords", "com.apple.Health", "com.yourcompany.PPClient", "net.kortina.labs.Venmo", "com.squareup.cash"].contains(bundle) { return true }
        return bundle.range(of: #"bank|pay|wallet|finance|invest|trading|broker|crypto|coin|money|cash|credit|chase|citi|amex|americanexpress|capitalone|wellsfargo|usaa|revolut|monzo|klarna|robinhood|schwab|fidelity|vanguard|etrade|wise|stripe|binance|kraken|metamask|password|keychain|lastpass|bitwarden|dashlane|keeper|authenticator|authy|duo|okta|health|medical|pharmacy|clinic|patient|insur|tax"#,
                            options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// The app that asks for approval must never be one that gets tapped. The helper refuses this too.
    static func isOurs(_ bundle: String) -> Bool {
        let bundle = bundle.lowercased()
        return bundle.contains("skydive-remote") || bundle.contains("ictrl")
    }
}

/// Which apps may be used. Kept on this iPhone; holds nothing from any conversation.
struct AppRules: Codable, Equatable {
    var always: Set<String> = []
    /// Sensitive apps the owner switched on.
    var unlocked: Set<String> = []

    enum Answer: Equatable { case yes, ask, off, never }
    func answer(_ bundle: String, once: Set<String>) -> Answer {
        if Apps.isOurs(bundle) || bundle == "com.apple.springboard" || bundle.isEmpty { return .never }
        if Apps.isSensitive(bundle), !unlocked.contains(bundle) { return .off }
        return always.contains(bundle) || once.contains(bundle) ? .yes : .ask
    }
}
