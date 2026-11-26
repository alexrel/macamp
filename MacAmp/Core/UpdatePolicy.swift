import Foundation

/// When to look and what counts as newer.
public enum UpdatePolicy {
    /// The startup check runs at most this often.
    public static let checkInterval: TimeInterval = 24 * 60 * 60

    public static func isDue(last: Date?, now: Date = Date(), interval: TimeInterval = checkInterval) -> Bool {
        guard let last else { return true }
        // A clock set back makes the last check look like the future: check.
        return now.timeIntervalSince(last) >= interval || last > now
    }

    /// Newer by build number when both are numbers, by version otherwise.
    public static func isNewer(_ manifest: UpdateManifest, than configuration: UpdateConfiguration) -> Bool {
        isNewer(build: manifest.build, version: manifest.version,
                thanBuild: configuration.build, version: configuration.version)
    }

    public static func isNewer(build: String, version: String, thanBuild currentBuild: String, version currentVersion: String) -> Bool {
        if let new = Int(build), let current = Int(currentBuild) { return new > current }
        return compare(version, currentVersion) == .orderedDescending
    }

    /// "0.10" is after "0.9": compared number by number, a leading "v" ignored.
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] {
            let trimmed = s.hasPrefix("v") ? String(s.dropFirst()) : s
            return trimmed.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Whether this Mac runs the release's minimum macOS.
    public static func systemSupports(_ minimum: String?,
                                      current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        guard let minimum, !minimum.isEmpty else { return true }
        let running = "\(current.majorVersion).\(current.minorVersion).\(current.patchVersion)"
        return compare(running, minimum) != .orderedAscending
    }
}
