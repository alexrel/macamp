import Foundation

/// Puts the new copy in place of the old one. A running app should not
/// replace itself, so a small shell script does it: it waits for the app to
/// quit, moves the old copy aside, moves the new one in (putting the old one
/// back if that fails) and opens the app again. The path stays the same, so
/// Dock items, login items and tools that run helpers inside it keep working.
public enum UpdateInstaller {
    /// How long the script waits for the app to quit before giving up (s).
    static let quitTimeout = 120
    static let scriptName = "install.sh"

    /// Why the app cannot be replaced where it is, nil when it can.
    public static func obstacle(for appURL: URL) -> UpdateError? {
        let path = appURL.resolvingSymlinksInPath().path
        if path.contains("/AppTranslocation/") { return .translocated }
        if (try? appURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true { return .readOnlyVolume }
        let folder = appURL.deletingLastPathComponent().path
        let files = FileManager.default
        guard files.isWritableFile(atPath: folder), files.isWritableFile(atPath: path) else { return .notWritable(folder) }
        return nil
    }

    /// Starts the script; the caller quits right after. With `relaunch` off
    /// (install when quitting) the app is not opened again.
    public static func start(_ update: PreparedUpdate, replacing appURL: URL, relaunch: Bool,
                             waitingFor processID: Int32 = ProcessInfo.processInfo.processIdentifier,
                             log: URL? = nil) throws {
        let log = log ?? defaultLog(for: appURL)
        let script = update.staging.appendingPathComponent(scriptName)
        do {
            try Data(installScript.utf8).write(to: script)
        } catch {
            throw UpdateError.helper(error.localizedDescription)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(processID), appURL.path, update.newApp.path,
                             update.staging.path, relaunch ? "1" : "0", String(quitTimeout)]
        process.standardInput = FileHandle.nullDevice
        if let log, let handle = openLog(log) {
            process.standardOutput = handle
            process.standardError = handle
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }
        do { try process.run() } catch { throw UpdateError.helper(error.localizedDescription) }
    }

    /// ~/Library/Logs/<App> Update.log: what the script did, for when it did not.
    public static func defaultLog(for appURL: URL) -> URL? {
        guard let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs", isDirectory: true) else { return nil }
        return logs.appendingPathComponent("\(appURL.deletingPathExtension().lastPathComponent) Update.log")
    }

    private static func openLog(_ url: URL) -> FileHandle? {
        let files = FileManager.default
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !files.fileExists(atPath: url.path) { files.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        _ = try? handle.seekToEnd()
        return handle
    }

    /// Arguments: pid, app path, new app path, staging folder, relaunch (1/0), timeout (s).
    static let installScript = #"""
    #!/bin/sh
    # AppUpdater: replaces the app once it has quit, then opens it again.
    pid="$1"; app="$2"; new="$3"; staging="$4"; relaunch="$5"; timeout="$6"
    trap '' HUP
    say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }

    ticks=0
    while kill -0 "$pid" 2>/dev/null; do
        sleep 0.2
        ticks=$((ticks + 1))
        if [ "$ticks" -ge $((timeout * 5)) ]; then
            say "the app did not quit; nothing replaced"
            rm -rf "$staging"
            exit 1
        fi
    done

    backup="$staging/previous.app"
    rm -rf "$backup"
    if ! mv "$app" "$backup"; then
        say "could not move $app aside; nothing replaced"
        rm -rf "$staging"
        exit 1
    fi
    if mv "$new" "$app"; then
        say "installed $app"
    else
        say "could not move the new copy in; the old one is back"
        mv "$backup" "$app"
    fi
    xattr -dr com.apple.quarantine "$app" 2>/dev/null
    touch "$app"
    if [ "$relaunch" = "1" ]; then open "$app"; fi
    rm -rf "$staging"
    exit 0
    """#
}
