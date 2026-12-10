import Foundation
import CryptoKit

/// Library ▸ Media Servers: UPnP AV / DLNA servers on the local network (NAS, MiniDLNA, Jellyfin, Plex...).
/// Off until Preferences ▸ Media Library ▸ Media Servers turns it on: no tree node, no multicast, no requests.
public struct UPnPServer: Hashable, Identifiable {
    /// The device's UDN ("uuid:…")
    public let id: String
    public let name: String
    /// ContentDirectory's control URL and its exact service type (":1" or newer), for the SOAP action
    let control: URL
    let serviceType: String
}

/// A folder or a track on a server (a DIDL-Lite container / item)
public struct UPnPEntry: Hashable, Identifiable {
    public let id: String
    public var title: String
    public var isFolder = false
    public var artist = ""
    public var album = ""
    public var genre = ""
    public var year = ""
    public var trackNumber = 0
    public var duration: TimeInterval = 0
    /// `upnp://` address of the file (nil for folders and items without an audio resource)
    public var url: URL?

    public var libraryItem: MediaLibraryItem {
        var item = MediaLibraryItem(url: url ?? URL(string: "upnp://invalid")!, title: title)
        item.artist = artist
        item.album = album
        item.length = duration
        item.trackNumber = trackNumber
        item.genre = genre
        item.year = year
        return item
    }
}

public struct UPnPError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

public enum UPnP {
    public static let scheme = "upnp"
    static let multicastHost = "239.255.255.250"
    static let multicastPort: UInt16 = 1900
    static let searchTarget = "urn:schemas-upnp-org:device:MediaServer:1"
    /// How long servers get to answer M-SEARCH (MX is what they're asked to stay under)
    static let searchSeconds: TimeInterval = 3
    static let searchMX = 2
    static let requestTimeout: TimeInterval = 15
    /// Browse asks for this many children at a time; `maxEntries` stops a runaway folder
    static let pageSize = 500
    static let maxEntries = 20_000

    // MARK: Discovery (SSDP)

    /// Servers answering on the local network, by name
    public static func discover() async throws -> [UPnPServer] {
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        let locations = try await Task.detached { try search() }.value
        let servers = await withTaskGroup(of: UPnPServer?.self) { group in
            for location in locations { group.addTask { try? await server(at: location) } }
            return await group.reduce(into: [UPnPServer]()) { if let s = $1 { $0.append(s) } }
        }
        // One device may answer from several interfaces
        var seen = Set<String>()
        return servers.filter { seen.insert($0.id).inserted }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static let blockedMessage = "macOS doesn't let MacAmp use the local network: System Settings ▸ Privacy & Security ▸ Local Network"

    /// M-SEARCH over UDP multicast; the description URLs (LOCATION) of everyone who answered in time
    static func search() throws -> [URL] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var wait = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = multicastPort.bigEndian
        inet_pton(AF_INET, multicastHost, &address.sin_addr)
        let message = Array(("M-SEARCH * HTTP/1.1\r\nHOST: \(multicastHost):\(multicastPort)\r\nMAN: \"ssdp:discover\"\r\n" +
                             "MX: \(searchMX)\r\nST: \(searchTarget)\r\n\r\n").utf8)
        // Ask on every network (Wi-Fi, Ethernet, a VM's bridge...): multicast otherwise leaves by the default route only.
        // UDP may drop a packet: ask twice.
        var delivered = false
        for var interface in multicastInterfaces() {
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &interface, socklen_t(MemoryLayout<in_addr>.size))
            for _ in 0..<2 {
                let sent = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                delivered = delivered || sent >= 0
            }
        }
        // Local Network access denied (macOS 15) shows up as "No route to host" everywhere
        if !delivered, errno == EHOSTUNREACH { throw UPnPError(message: blockedMessage) }
        var found: [URL] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(searchSeconds)
        while Date() < deadline {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0, let location = location(in: String(decoding: buffer[0..<count], as: UTF8.self)) else { continue }
            if !found.contains(location) { found.append(location) }
        }
        return found
    }

    /// IPv4 addresses of the networks that are up and take multicast (not loopback); the default route's if none
    static func multicastInterfaces() -> [in_addr] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [in_addr(s_addr: INADDR_ANY)] }
        defer { freeifaddrs(list) }
        var found: [in_addr] = []
        var next = list
        while let entry = next?.pointee {
            next = entry.ifa_next
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_MULTICAST != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if !found.contains(where: { $0.s_addr == ip.s_addr }) { found.append(ip) }
        }
        return found.isEmpty ? [in_addr(s_addr: INADDR_ANY)] : found
    }

    /// LOCATION header of an SSDP answer
    static func location(in answer: String) -> URL? {
        for line in answer.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":"), line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "location" else { continue }
            return URL(string: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    static func server(at location: URL) async throws -> UPnPServer? {
        parseDescription(try await fetch(URLRequest(url: location, timeoutInterval: requestTimeout)), location: location)
    }

    /// The device description: its name, UDN and ContentDirectory (nil for a device without one)
    static func parseDescription(_ data: Data, location: URL) -> UPnPServer? {
        guard let root = UPnPElement.parse(data), let device = root.first("device") else { return nil }
        let base = root.first("URLBase").flatMap { URL(string: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? location
        guard let service = root.all("service").first(where: { $0.first("serviceType")?.text.contains(":ContentDirectory:") == true }),
              let type = service.first("serviceType")?.text.trimmingCharacters(in: .whitespacesAndNewlines),
              let path = service.first("controlURL")?.text.trimmingCharacters(in: .whitespacesAndNewlines),
              let control = URL(string: path, relativeTo: base)?.absoluteURL else { return nil }
        let name = device.first("friendlyName")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? location.host ?? "Media Server"
        let udn = device.first("UDN")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? location.absoluteString
        return UPnPServer(id: udn, name: name, control: control, serviceType: type)
    }

    // MARK: Browse (ContentDirectory)

    /// Folders and audio tracks inside a folder ("0" is the server's root), in the server's order
    public static func browse(_ server: UPnPServer, folder: String) async throws -> [UPnPEntry] {
        var entries: [UPnPEntry] = []
        var start = 0
        while start < maxEntries {
            let page = try parseBrowse(try await fetch(browseRequest(server, folder: folder, start: start)))
            entries += page.entries
            start += page.returned
            if page.returned == 0 || start >= page.total { break }
        }
        return entries
    }

    static func browseRequest(_ server: UPnPServer, folder: String, start: Int) -> URLRequest {
        var request = URLRequest(url: server.control, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(server.serviceType)#Browse\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:Browse xmlns:u="\(escaped(server.serviceType))"><ObjectID>\(escaped(folder))</ObjectID>\
        <BrowseFlag>BrowseDirectChildren</BrowseFlag><Filter>*</Filter><StartingIndex>\(start)</StartingIndex>\
        <RequestedCount>\(pageSize)</RequestedCount><SortCriteria></SortCriteria></u:Browse></s:Body></s:Envelope>
        """.utf8)
        return request
    }

    /// A BrowseResponse: the DIDL-Lite inside `Result`, how many came and how many there are; a SOAP fault throws
    static func parseBrowse(_ data: Data) throws -> (entries: [UPnPEntry], returned: Int, total: Int) {
        guard let envelope = UPnPElement.parse(data) else { throw UPnPError(message: "Not a media server answer") }
        if let fault = envelope.all("Fault").first {
            let text = fault.all("errorDescription").first?.text ?? fault.all("faultstring").first?.text ?? "Server error"
            throw UPnPError(message: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let result = envelope.all("Result").first else { throw UPnPError(message: "Not a media server answer") }
        let entries = UPnPElement.parse(Data(result.text.utf8)).map(parseDIDL) ?? []
        let returned = Int(envelope.all("NumberReturned").first?.text.trimmingCharacters(in: .whitespaces) ?? "") ?? entries.count
        let total = Int(envelope.all("TotalMatches").first?.text.trimmingCharacters(in: .whitespaces) ?? "") ?? returned
        return (entries, returned, total)
    }

    /// Containers become folders; items become tracks when they have an audio resource over HTTP
    static func parseDIDL(_ didl: UPnPElement) -> [UPnPEntry] {
        didl.children.compactMap { node in
            // Servers pass CP1251 tags on as Latin-1 ("Ñâîáîäà"), as Synology does: repaired like local tags
            func text(_ name: String) -> String {
                TextEncoding.repairCyrillic(node.first(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            }
            guard let id = node.attributes["id"] else { return nil }
            var entry = UPnPEntry(id: id, title: text("title"))
            switch node.name {
            case "container":
                entry.isFolder = true
                return entry
            case "item":
                let audio = node.children.first { res in
                    guard res.name == "res", let info = res.attributes["protocolInfo"]?.split(separator: ":", omittingEmptySubsequences: false),
                          info.count >= 3, info[0] == "http-get" else { return false }
                    return info[2].hasPrefix("audio/") || text("class").hasPrefix("object.item.audioItem")
                }
                guard let audio, let res = URL(string: audio.text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
                let mime = audio.attributes["protocolInfo"]?.split(separator: ":", omittingEmptySubsequences: false).dropFirst(2).first.map(String.init) ?? ""
                entry.url = trackURL(res: res, mime: mime)
                guard entry.url != nil else { return nil }
                entry.artist = TextEncoding.repairCyrillic(node.children.first { $0.name == "artist" || $0.name == "creator" }?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                entry.album = text("album")
                entry.genre = text("genre")
                entry.year = String(text("date").prefix(4))
                entry.trackNumber = Int(text("originalTrackNumber")) ?? 0
                entry.duration = audio.attributes["duration"].map(seconds) ?? 0
                return entry
            default:
                return nil
            }
        }
    }

    /// DIDL duration "H+:MM:SS[.F+]" → seconds
    static func seconds(_ duration: String) -> TimeInterval {
        duration.split(separator: ":").reduce(0) { $0 * 60 + (TimeInterval($1) ?? 0) }
    }

    // MARK: Tracks

    /// Extensions for resources whose path has none (the cached file needs one for the decoder)
    static let mimeExtensions = ["audio/mpeg": "mp3", "audio/mp3": "mp3", "audio/flac": "flac", "audio/x-flac": "flac",
                                 "audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/aac": "aac", "audio/wav": "wav", "audio/x-wav": "wav",
                                 "audio/aiff": "aiff", "audio/x-aiff": "aiff", "audio/ogg": "ogg", "audio/opus": "opus",
                                 "audio/x-ms-wma": "wma", "audio/x-ape": "ape", "audio/dsf": "dsf", "audio/x-dsf": "dsf"]

    /// The playlist entry: the server's http address under `upnp://`, the type in the fragment when the path has none.
    /// shortcut: the server's IP is in the entry, saved playlists stop playing if the NAS gets a new one; switch to upnp://<UDN>/<object id> if that bites
    static func trackURL(res: URL, mime: String) -> URL? {
        guard res.scheme?.lowercased() == "http", var components = URLComponents(url: res, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = scheme
        if res.pathExtension.isEmpty, let ext = mimeExtensions[mime.lowercased()] { components.fragment = ext }
        return components.url
    }

    public static func isTrack(_ url: URL) -> Bool { url.scheme == scheme }

    static func httpURL(_ url: URL) -> URL? {
        guard isTrack(url), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "http"
        components.fragment = nil
        return components.url
    }

    static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacAmp/UPnP", isDirectory: true)
    }

    /// Where the track's download lives in the cache: a hash of its address plus the type
    static func cacheFile(for url: URL) -> URL? {
        guard let source = httpURL(url) else { return nil }
        let name = SHA256.hash(data: Data(source.absoluteString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let ext = url.pathExtension.isEmpty ? (url.fragment ?? "mp3") : url.pathExtension.lowercased()
        return cacheFolder.appendingPathComponent(name + "." + ext)
    }

    static func streamRequest(for url: URL) throws -> URLRequest {
        guard let source = httpURL(url) else { throw UPnPError(message: "Not a media server track") }
        var request = URLRequest(url: source)
        request.setValue(AppConstants.App.apiUserAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// The track as a local file, downloaded once into the cache (types only a plug-in decodes, servers without Range).
    /// Only for what can't be read as it plays (RemoteTrack.open): types a plug-in decodes, servers without Range requests
    public static func localFile(for url: URL) async throws -> URL {
        guard let file = cacheFile(for: url) else { throw UPnPError(message: "Not a media server track") }
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return file
        }
        return try await CacheStore.download(try streamRequest(for: url), to: file) { response, _ in
            if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UPnPError(message: "Server answered HTTP \(http.statusCode)") }
        }
    }

    // MARK: Helpers

    static func fetch(_ request: URLRequest) async throws -> Data {
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        let (data, response) = try await MacAmpNetwork.session.data(for: request)
        // A SOAP fault comes with HTTP 500 and a body that says why
        if let http = response as? HTTPURLResponse, http.statusCode != 200, http.statusCode != 500 {
            throw UPnPError(message: "Server answered HTTP \(http.statusCode)")
        }
        return data
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// A plain XML tree with namespace prefixes dropped, enough for device descriptions, SOAP and DIDL-Lite
final class UPnPElement {
    let name: String
    let attributes: [String: String]
    var text = ""
    var children: [UPnPElement] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    /// The first child with this name, else the first one deeper
    func first(_ name: String) -> UPnPElement? { children.first { $0.name == name } ?? children.lazy.compactMap { $0.first(name) }.first }
    /// Every element with this name below this one, in document order
    func all(_ name: String) -> [UPnPElement] { children.flatMap { ($0.name == name ? [$0] : []) + $0.all(name) } }

    static func parse(_ data: Data) -> UPnPElement? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = builder
        return parser.parse() ? builder.root : nil
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: UPnPElement?
        var stack: [UPnPElement] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let element = UPnPElement(name: name, attributes: attributes)
            if let parent = stack.last { parent.children.append(element) } else { root = element }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { stack.removeLast() }
        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
        func parser(_ parser: XMLParser, foundCDATA block: Data) { stack.last?.text += String(decoding: block, as: UTF8.self) }
    }
}

/// A file on a server (Subsonic, media servers): read over the network as it plays, seekable, nothing kept on disk.
/// Types only a plug-in decodes, and servers without Range requests, fall back to a copy downloaded into the cache.
enum RemoteTrack {
    static func isTrack(_ url: URL) -> Bool { Subsonic.isTrack(url) || UPnP.isTrack(url) }

    /// The file's type: the path's extension, else the one the media server's MIME type gave (in the fragment)
    static func type(of url: URL) -> String {
        (url.pathExtension.isEmpty ? url.fragment ?? "" : url.pathExtension).lowercased()
    }

    /// Opened over the network; nil when it has to play from a downloaded copy instead
    static func open(_ url: URL) async throws -> RemoteAudioFile? {
        // Already downloaded (a plug-in type, or before 0.16): no need for the network
        if let cached = cacheFile(for: url), FileManager.default.fileExists(atPath: cached.path) { return nil }
        let type = type(of: url)
        guard type.isEmpty || RemoteAudioFile.streamableTypes[type] != nil else { return nil }
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        let request = try UPnP.isTrack(url) ? UPnP.streamRequest(for: url) : Subsonic.streamRequest(for: url)
        do {
            return try await RemoteAudioFile.open(request, type: type)
        } catch RemoteReadError.noRanges {
            return nil
        } catch RemoteReadError.unreadable {
            // Core Audio can't read it as it arrives (an unknown type, a server's error page): the download path says why
            return nil
        }
    }

    static func cacheFile(for url: URL) -> URL? { Subsonic.cacheFile(for: url) ?? UPnP.cacheFile(for: url) }

    static func localFile(for url: URL) async throws -> URL {
        UPnP.isTrack(url) ? try await UPnP.localFile(for: url) : try await Subsonic.localFile(for: url)
    }
}

/// What the Library shows: whether it's on and the servers found, looked for once per Library session or on Refresh
@MainActor
public final class UPnPLibrary: ObservableObject {
    public static let shared = UPnPLibrary()
    @Published public private(set) var isEnabled = PersistenceManager.shared.state.upnpEnabled
    @Published public private(set) var servers: [UPnPServer] = []
    @Published public private(set) var searching = false
    /// Why the last search found nothing (network off, local network blocked), else nil
    @Published public private(set) var error: String?

    public func setEnabled(_ on: Bool) {
        PersistenceManager.shared.state.upnpEnabled = on
        PersistenceManager.shared.scheduleSave()
        isEnabled = on
        servers = []
        if on { refresh(); return }
        switch LibraryNavigation.shared.node {
        case .mediaServers, .mediaServer: LibraryNavigation.shared.node = .localMedia
        default: break
        }
    }

    public func refresh() {
        guard isEnabled, !searching else { return }
        searching = true
        Task { @MainActor in
            do {
                servers = try await UPnP.discover()
                error = nil
            } catch {
                servers = []
                self.error = error.localizedDescription
            }
            searching = false
        }
    }

    /// Opening the Library looks for servers once
    public func refreshIfNeeded() {
        if servers.isEmpty { refresh() }
    }
}
