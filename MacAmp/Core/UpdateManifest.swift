import Foundation

/// What a release publishes next to its archive (`update.json`): which copy of
/// which app it is, where the zipped .app lies, its size and SHA-256, and an
/// Ed25519 signature over all of that made with the developer's private key.
public struct UpdateManifest: Codable, Equatable, Sendable {
    public var bundleIdentifier: String
    /// Shown to people: "1.2.0".
    public var version: String
    /// Compared: CFBundleVersion, a number that only grows.
    public var build: String
    public var minimumSystemVersion: String?
    /// The zipped .app (`ditto -c -k --keepParent`).
    public var url: URL
    public var size: Int64
    /// Lowercase hex.
    public var sha256: String
    /// Base64 Ed25519 signature over `signedMessage`.
    public var signature: String
    /// What changed, Markdown.
    public var notes: String
    /// The release page, for those who would rather download it themselves.
    public var page: URL?
    public var published: Date?

    public init(bundleIdentifier: String, version: String, build: String, minimumSystemVersion: String? = nil,
                url: URL, size: Int64, sha256: String, signature: String = "", notes: String = "",
                page: URL? = nil, published: Date? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.build = build
        self.minimumSystemVersion = minimumSystemVersion
        self.url = url
        self.size = size
        self.sha256 = sha256.lowercased()
        self.signature = signature
        self.notes = notes
        self.page = page
        self.published = published
    }

    /// The bytes the signature covers: everything that decides what gets installed.
    /// Notes and the page are left out so they can be corrected after release.
    public var signedMessage: Data {
        Data(["app-updater-v1", bundleIdentifier, version, build, minimumSystemVersion ?? "",
              url.absoluteString, String(size), sha256.lowercased()].joined(separator: "\n").utf8)
    }

    /// "1.2.0 (312)".
    public var fullVersion: String { "\(version) (\(build))" }

    public static func decode(_ data: Data) throws -> UpdateManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(UpdateManifest.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
