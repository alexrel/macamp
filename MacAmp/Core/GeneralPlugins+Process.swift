import Foundation

final class GeneralPluginProcess: @unchecked Sendable {
    let plugin: PluginManager.General
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let lines = PluginLineBuffer()
    /// A plug-in that stops reading stdin blocks only this queue, never the player
    private let writes = DispatchQueue(label: "MacAmp.GeneralPlugin.stdin")
    private let onLine: @Sendable (String, Bool) -> Void
    private let onStderr: @Sendable (String) -> Void
    private let onExit: @Sendable (Bool) -> Void
    private let lock = NSLock()
    private var stopping = false

    init(plugin: PluginManager.General,
         onLine: @escaping @Sendable (String, Bool) -> Void,
         onStderr: @escaping @Sendable (String) -> Void,
         onExit: @escaping @Sendable (Bool) -> Void) {
        self.plugin = plugin
        self.onLine = onLine
        self.onStderr = onStderr
        self.onExit = onExit
    }

    var isRunning: Bool { process.isRunning }
    var processIdentifier: Int32? { process.isRunning ? process.processIdentifier : nil }

    func start() throws {
        process.executableURL = plugin.tool
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // Closed: the handler would be called for it without end
            guard let self, !data.isEmpty else { handle.readabilityHandler = nil; return }
            for item in self.lines.append(data) {
                self.onLine(item.line, item.oversized)
            }
        }
        errors.fileHandleForReading.readabilityHandler = { [onStderr] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { onStderr(text) }
        }
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.output.fileHandleForReading.readabilityHandler = nil
            self.errors.fileHandleForReading.readabilityHandler = nil
            self.lock.lock(); let expected = self.stopping; self.lock.unlock()
            self.onExit(expected)
        }
        // A crashed plug-in must not take MacAmp down with SIGPIPE: writes fail with EPIPE instead
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    func send(_ object: [String: Any]) {
        guard process.isRunning, let data = Self.line(object) else { return }
        write(data)
    }

    static func line(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        data.append(0x0a)
        return data
    }

    func write(_ data: Data) {
        writes.async { [input] in
            try? input.fileHandleForWriting.write(contentsOf: data) // closed: the plug-in's exit is handled on its own
        }
    }

    func requestQuit() {
        lock.lock(); stopping = true; lock.unlock()
        send(["event": "quit"])
    }

    func terminate() { if process.isRunning { process.terminate() } }
}

final class PluginLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var oversized = false

    func append(_ chunk: Data) -> [(line: String, oversized: Bool)] {
        lock.lock(); defer { lock.unlock() }
        var result: [(String, Bool)] = []
        var slice = chunk[...]
        let limit = GeneralPluginHost.Constants.maxLineBytes
        while let newline = slice.firstIndex(of: 0x0a) {
            if oversized {
                oversized = false
                data.removeAll(keepingCapacity: true)
                result.append(("", true))
            } else {
                data.append(slice[..<newline])
                if data.count > limit {
                    result.append(("", true))
                } else if !data.isEmpty {
                    result.append((String(decoding: data, as: UTF8.self), false))
                }
                data.removeAll(keepingCapacity: true)
            }
            slice = slice[slice.index(after: newline)...]
        }
        if !slice.isEmpty && !oversized {
            if data.count + slice.count > limit {
                oversized = true
                data.removeAll(keepingCapacity: true)
            } else {
                data.append(slice)
            }
        }
        return result
    }
}
