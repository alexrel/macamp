import Foundation

/// Reads the manifest and downloads the archive.
public enum UpdateFeed {
    static let timeout: TimeInterval = 30

    /// The latest release, already checked: it is for this app and signed with its key.
    public static func latest(for configuration: UpdateConfiguration, session: URLSession = .shared) async throws -> UpdateManifest {
        var request = URLRequest(url: configuration.feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError.badResponse(status) }
        guard let manifest = try? UpdateManifest.decode(data) else { throw UpdateError.badManifest }
        try validate(manifest, for: configuration)
        return manifest
    }

    public static func validate(_ manifest: UpdateManifest, for configuration: UpdateConfiguration) throws {
        guard manifest.bundleIdentifier == configuration.bundleIdentifier else {
            throw UpdateError.otherApp(manifest.bundleIdentifier)
        }
        guard UpdateSignature.isValid(manifest, publicKey: configuration.publicKey) else { throw UpdateError.badSignature }
    }

    /// Downloads `url` into `target` (replacing it), reporting the fraction done.
    /// Cancelling the calling task stops the download.
    public static func download(_ url: URL, to target: URL, session: URLSession = .shared,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        let box = DownloadBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let task = session.downloadTask(with: url) { file, response, error in
                    // The temporary file is removed once this returns: move it now.
                    done.resume(with: Result {
                        guard let file else { throw error ?? URLError(.unknown) }
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        guard status == 200 else { throw UpdateError.badResponse(status) }
                        try? FileManager.default.removeItem(at: target)
                        try FileManager.default.moveItem(at: file, to: target)
                    })
                }
                box.start(task, progress: progress)
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Holds the running download for cancellation and its progress observation.
private final class DownloadBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var observation: NSKeyValueObservation?
    private var cancelled = false

    func start(_ task: URLSessionDownloadTask, progress: @escaping @Sendable (Double) -> Void) {
        lock.lock(); defer { lock.unlock() }
        self.task = task
        observation = task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
        if cancelled { task.cancel() } else { task.resume() }
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        task?.cancel()
    }

    deinit { observation?.invalidate() }
}
