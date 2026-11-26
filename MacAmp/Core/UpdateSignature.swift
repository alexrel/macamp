import Foundation
import CryptoKit

/// The manifest's Ed25519 signature and the archive's SHA-256. Without a
/// Developer ID this is what proves a download came from the developer: the
/// private key stays on their Mac, the public key ships inside the app.
public enum UpdateSignature {
    public static func sign(_ manifest: UpdateManifest, with key: Curve25519.Signing.PrivateKey) throws -> String {
        try key.signature(for: manifest.signedMessage).base64EncodedString()
    }

    public static func isValid(_ manifest: UpdateManifest, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              let signature = Data(base64Encoded: manifest.signature) else { return false }
        return key.isValidSignature(signature, for: manifest.signedMessage)
    }

    /// Lowercase hex SHA-256 of a file, read in pieces.
    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Throws unless the downloaded file is exactly the one the manifest names.
    public static func verify(archive: URL, against manifest: UpdateManifest) throws {
        let size = (try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? -1
        guard size == manifest.size else { throw UpdateError.sizeMismatch }
        guard try sha256(of: archive) == manifest.sha256.lowercased() else { throw UpdateError.checksumMismatch }
    }
}
