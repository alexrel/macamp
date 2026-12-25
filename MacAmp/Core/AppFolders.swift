import Foundation

extension URL {
    /// ~/Library/Application Support/MacAmp/<name>
    static func macAmpSupport(_ name: String = "") -> URL { macAmpFolder(.applicationSupportDirectory, name) }

    /// ~/Library/Caches/MacAmp/<name>
    static func macAmpCaches(_ name: String) -> URL { macAmpFolder(.cachesDirectory, name) }

    private static func macAmpFolder(_ parent: FileManager.SearchPathDirectory, _ name: String) -> URL {
        let folder = FileManager.default.urls(for: parent, in: .userDomainMask)[0].appendingPathComponent("MacAmp", isDirectory: true)
        return name.isEmpty ? folder : folder.appendingPathComponent(name, isDirectory: true)
    }
}

extension Sequence where Element == UInt8 {
    /// A digest as lowercase hex digits: cache file names, API signatures
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
