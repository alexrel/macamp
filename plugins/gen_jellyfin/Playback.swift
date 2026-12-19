import Foundation
import Network

// MacAmp accepts URLs only. Give it a per-play local URL and keep Jellyfin authorization on the upstream request.
struct AudioSource {
    let client: Jellyfin
    let entry: Entry
    let album: String?
    let request: URLRequest
    let first: Data
    let size: Int
    let mime: String
    static let block = 256 << 10

    static func open(_ entry: Entry, album: String?, client: Jellyfin) async throws -> AudioSource {
        let path = "Audio/\(entry.id)/stream"
        var request = try entry.transcode
            ? client.request(path + ".mp3", ["audioCodec": "mp3", "audioBitRate": "320000"])
            : client.request(path, ["static": "true"])
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if !entry.transcode { request.setValue("bytes=0-\(block - 1)", forHTTPHeaderField: "Range") }
        let (bytes, response) = try await client.session.bytes(for: request)
        defer { bytes.task.cancel() }
        try Jellyfin.check(response)
        guard let http = response as? HTTPURLResponse, let mime = response.mimeType,
              mime.hasPrefix("audio/") || ["application/octet-stream", "video/mp4"].contains(mime) else {
            throw Failure("Jellyfin did not return audio.")
        }
        let data: Data
        let size: Int
        if http.statusCode == 206 {
            guard let range = http.value(forHTTPHeaderField: "Content-Range"),
                  let total = range.split(separator: "/").last.flatMap({ Int($0) }), total > 0,
                  range == "bytes 0-\(min(total, block) - 1)/\(total)" else { throw Failure("Invalid Jellyfin byte range.") }
            data = try await Jellyfin.read(bytes, response, block)
            guard data.count == min(block, total) else { throw Failure("Incomplete audio block.") }
            size = total
        } else {
            // shortcut: buffer conversions and non-seekable songs up to 64 MiB, use a disk cache if larger files are needed.
            data = try await Jellyfin.read(bytes, response, 64 << 20)
            size = data.count
            guard size > 0, response.expectedContentLength < 0 || size == response.expectedContentLength else {
                throw Failure("Incomplete audio download.")
            }
        }
        return AudioSource(client: client, entry: entry, album: album, request: request, first: data, size: size, mime: mime)
    }

    func read(_ start: Int, _ end: Int) async throws -> Data {
        if end < first.count { return first.subdata(in: start..<(end + 1)) }
        var request = request
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await client.session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              http.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(end)/\(size)" else {
            throw Failure("Invalid Jellyfin byte range.")
        }
        let data = try await Jellyfin.read(bytes, response, end - start + 1)
        guard data.count == end - start + 1 else { throw Failure("Incomplete audio block.") }
        return data
    }

    func cover() async throws -> Data {
        for id in [album, entry.id].compactMap({ $0 }) {
            let image = try client.request("Items/\(id)/Images/Primary", ["maxWidth":"600","format":"Jpg"])
            if let data = try? await client.data(image, limit: 8 << 20), data.starts(with: [0xff, 0xd8]) { return data }
        }
        throw Failure("No cover.")
    }
}

@MainActor
final class Relay {
    private var listener: NWListener?
    private var active: String?
    private var sources: [(path: String, url: String, audio: AudioSource)] = []
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    func stop() {
        listener?.cancel()
        listener = nil
        active = nil
        sources.removeAll()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
    }

    func resolve(_ url: String, source: AudioSource) async throws -> JSON {
        if listener == nil {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let server = try NWListener(using: parameters)
            server.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            server.start(queue: .main)
            listener = server
        }
        for _ in 0..<50 where (listener?.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        try Task.checkCancellation()
        guard let port = listener?.port, port.rawValue != 0 else { stop(); throw Failure("Local playback unavailable.") }
        let path = "/" + UUID().uuidString
        let base = "http://127.0.0.1:\(port)\(path)"
        sources.append((path, url, source))
        // A skipped resolve never gets a track event. Keep only the active and most recent loads.
        if sources.count > 3, let old = sources.firstIndex(where: { $0.path != active }) { sources.remove(at: old) }
        expire(path, after: 30)
        let type = source.entry.transcode ? "mp3" : source.entry.type
        return ["cmd": "resolved", "url": url, "stream": base + "/audio." + type, "art": base + "/cover.jpg"]
    }

    func loaded(_ url: String) -> Bool {
        let path = sources.last(where: { $0.url == url })?.path
        if let active, active != path { expire(active, after: 12) }
        active = path
        return path != nil
    }

    func ended() {
        if let active { sources.removeAll { $0.path == active } }
        active = nil
    }

    private func expire(_ path: String, after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, active != path else { return }
            sources.removeAll { $0.path == path }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, connections.count < 12 else { connection.cancel(); return }
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: .main)
        receive(connection, Data())
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self, weak connection] in
            if let connection { self?.close(connection) }
        }
    }

    private func close(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = nil
        connection.cancel()
    }

    private func receive(_ connection: NWConnection, _ partial: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192 - partial.count) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, let data, !data.isEmpty, error == nil else { self?.close(connection); return }
                let buffer = partial + data
                if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                    await self.serve(connection, String(decoding: buffer, as: UTF8.self))
                } else if !done && buffer.count < 8192 { self.receive(connection, buffer) }
                else { self.close(connection) }
            }
        }
    }

    private func serve(_ connection: NWConnection, _ request: String) async {
        let lines = request.components(separatedBy: "\r\n")
        let fields = lines[0].split(separator: " ")
        let headers = lines.dropFirst().map { $0.lowercased() }
        guard let port = listener?.port, fields.count == 3, fields[0] == "GET",
              headers.filter({ $0.hasPrefix("host:") }) == ["host: 127.0.0.1:\(port)"],
              !headers.contains(where: { $0.hasPrefix("origin:") }),
              let source = sources.first(where: { fields[1].hasPrefix($0.path + "/") }) else {
            reply(connection, "403 Forbidden"); return
        }
        let audio = source.audio
        do {
            if fields[1] == source.path + "/cover.jpg" {
                let data = try await audio.cover()
                reply(connection, "200 OK", "Content-Type: image/jpeg\r\n", data)
                return
            }
            let type = audio.entry.transcode ? "mp3" : audio.entry.type
            let ranges = headers.filter { $0.hasPrefix("range: bytes=") }
            guard fields[1] == source.path + "/audio." + type, ranges.count == 1 else {
                reply(connection, "404 Not Found"); return
            }
            let offsets = ranges[0].dropFirst("range: bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            guard offsets.count == 2, let start = Int(offsets[0]), let last = Int(offsets[1]),
                  start >= 0, start < audio.size, last >= start, last - start < AudioSource.block else {
                reply(connection, "416 Range Not Satisfiable"); return
            }
            let end = min(last, audio.size - 1)
            let data = try await audio.read(start, end)
            let headers = "Content-Type: \(audio.mime)\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(start)-\(end)/\(audio.size)\r\n"
            reply(connection, "206 Partial Content", headers, data)
        } catch { reply(connection, "502 Bad Gateway") }
    }

    private func reply(_ connection: NWConnection, _ status: String, _ headers: String = "", _ body: Data = Data()) {
        let header = "HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close(connection) }
        })
    }
}
