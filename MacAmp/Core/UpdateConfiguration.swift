import Foundation

/// The running app and where its updates come from. Read from Info.plist, so
/// the same code serves every app: a build without both keys does not update.
public struct UpdateConfiguration: Sendable, Equatable {
    /// Info.plist: the manifest's address, e.g.
    /// https://github.com/owner/repo/releases/latest/download/update.json
    public static let feedKey = "AppUpdaterFeedURL"
    /// Info.plist: the Ed25519 public key, base64 (`updater-tool public-key`).
    public static let publicKeyKey = "AppUpdaterPublicKey"

    public let feedURL: URL
    public let publicKey: Data
    public let bundleIdentifier: String
    public let name: String
    public let version: String
    public let build: String
    /// The .app being replaced.
    public let appURL: URL

    public init(feedURL: URL, publicKey: Data, bundleIdentifier: String, name: String,
                version: String, build: String, appURL: URL) {
        self.feedURL = feedURL
        self.publicKey = publicKey
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.version = version
        self.build = build
        self.appURL = appURL
    }

    /// Nil when the bundle names no feed or key (a development build, a fork).
    public init?(bundle: Bundle = .main) {
        func value(_ key: String) -> String? {
            (bundle.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces)
                .nilIfEmpty
        }
        guard let feed = value(Self.feedKey).flatMap(URL.init(string:)), feed.scheme == "https",
              let key = value(Self.publicKeyKey).flatMap({ Data(base64Encoded: $0) }), key.count == 32,
              let identifier = bundle.bundleIdentifier else { return nil }
        self.init(feedURL: feed, publicKey: key, bundleIdentifier: identifier,
                  name: value("CFBundleName") ?? bundle.bundleURL.deletingPathExtension().lastPathComponent,
                  version: value("CFBundleShortVersionString") ?? "0",
                  build: value("CFBundleVersion") ?? "0",
                  appURL: bundle.bundleURL)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
