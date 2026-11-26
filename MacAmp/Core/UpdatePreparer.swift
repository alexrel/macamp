import Foundation

/// A downloaded, checked and unpacked copy waiting to replace the running app.
public struct PreparedUpdate: Sendable, Equatable {
    public let manifest: UpdateManifest
    /// The new .app inside `staging`.
    public let newApp: URL
    /// A private folder on the app's volume, so the swap is a rename.
    public let staging: URL
}

/// Download to staging, check, unpack, check again.
public enum UpdatePreparer {
    /// A fresh folder on the same volume as `appURL`, removed by the installer.
    public static func stagingDirectory(near appURL: URL) throws -> URL {
        let parent = appURL.deletingLastPathComponent()
        let base = (try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: parent, create: true))
            ?? FileManager.default.temporaryDirectory
        let staging = base.appendingPathComponent("AppUpdater-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        return staging
    }

    /// Everything up to the swap. The app keeps running untouched until the
    /// installer is started; a failure leaves nothing behind.
    public static func prepare(_ manifest: UpdateManifest, for configuration: UpdateConfiguration,
                               session: URLSession = .shared,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> PreparedUpdate {
        try UpdateFeed.validate(manifest, for: configuration)
        guard UpdatePolicy.systemSupports(manifest.minimumSystemVersion) else {
            throw UpdateError.unsupportedSystem(manifest.minimumSystemVersion ?? "")
        }
        if let obstacle = UpdateInstaller.obstacle(for: configuration.appURL) { throw obstacle }
        let staging = try stagingDirectory(near: configuration.appURL)
        do {
            let archive = staging.appendingPathComponent(manifest.url.lastPathComponent.nilIfEmpty ?? "update.zip")
            try await UpdateFeed.download(manifest.url, to: archive, session: session, progress: progress)
            try Task.checkCancellation()
            try UpdateSignature.verify(archive: archive, against: manifest)
            let newApp = try unpack(archive, into: staging, expecting: manifest, for: configuration)
            try? FileManager.default.removeItem(at: archive)
            return PreparedUpdate(manifest: manifest, newApp: newApp, staging: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Unzips the archive and checks the one .app in it: the same app, the
    /// promised build, an intact code signature. Quarantine is removed.
    public static func unpack(_ archive: URL, into staging: URL, expecting manifest: UpdateManifest,
                              for configuration: UpdateConfiguration) throws -> URL {
        let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
        try? FileManager.default.removeItem(at: unpacked)
        let unzip = Shell.run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])
        guard unzip.status == 0 else { throw UpdateError.archive(unzip.output.nilIfEmpty ?? "ditto failed") }

        let apps = (try? FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "app" } ?? []
        guard apps.count == 1, let app = apps.first else { throw UpdateError.archive("expected one app, found \(apps.count)") }
        guard let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier else {
            throw UpdateError.archive("\(app.lastPathComponent) is not an app")
        }
        guard identifier == configuration.bundleIdentifier else { throw UpdateError.otherApp(identifier) }
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        guard build == manifest.build else {
            throw UpdateError.archive("it holds build \(build ?? "none"), the release says \(manifest.build)")
        }

        // Downloaded by the app itself, so not quarantined; cleared in case a proxy or tool added it.
        _ = Shell.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        let check = Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        guard check.status == 0 else { throw UpdateError.codeSignature(check.output.nilIfEmpty ?? "codesign failed") }
        return app
    }
}

/// Runs a system tool and collects what it printed.
enum Shell {
    static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, text)
    }
}
