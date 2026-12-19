import Foundation

// The optional window chooses a collection. MacAmp keeps its own search, columns, Play and Enqueue.
@MainActor
final class Browser {
    private unowned let plugin: Plugin
    private var visible = false
    private var folder = ""
    private var rows: [JSON] = []
    private var loading: Task<Void, Never>?
    private var first = 0
    private let pageSize = 1000
    private(set) var selection = "music"

    init(_ plugin: Plugin) { self.plugin = plugin }

    func reset() {
        selection = "music"
        open("")
    }

    func handle(_ event: String, _ obj: JSON) {
        switch event {
        case "window_shown":
            visible = true
            refresh()
        case "window_hidden":
            visible = false
            loading?.cancel()
            rows = []
        case "window_control" where visible:
            switch obj["id"] as? String {
            case "all": choose("music"); open("")
            case "back": open(folder.hasPrefix("artist/") ? "artists" : "")
            case "prev" where first >= pageSize: first -= pageSize; display()
            case "next" where first + pageSize < rows.count: first += pageSize; display()
            default: break
            }
        case "window_click" where visible:
            guard let line = obj["line"] as? Int, (0..<pageSize).contains(line),
                  rows.indices.contains(first + line), let id = rows[first + line]["folder"] as? String else { return }
            if id == "artists" || id == "playlists" { open(id) }
            else if id.hasPrefix("artist/") {
                choose("songs/" + id.dropFirst(7))
                open(id)
            } else {
                choose(id)
                send("window_select", ["line":line])
            }
        default: break
        }
    }

    private func choose(_ id: String) {
        selection = id
        plugin.send(["cmd":"library_changed"])
    }

    private func open(_ id: String) {
        folder = id
        first = 0
        refresh()
    }

    func refresh() {
        loading?.cancel()
        guard visible else { return }
        rows = []
        guard let client = plugin.client else { display("Connect to Jellyfin in Configure."); return }
        let target = folder
        if target == "playlists" { display("Loading playlists...") }
        loading = Task {
            do {
                var items = try await plugin.browse(client, target, nil)
                guard !Task.isCancelled, client === plugin.client else { return }
                if target.hasPrefix("artist/") {
                    items.insert(["folder":"songs/" + target.dropFirst(7), "title":"All songs by this artist"], at:0)
                }
                rows = items
                display("No items.")
            } catch {
                if !Task.isCancelled && client === plugin.client { display(Failure.describe(error)) }
            }
        }
    }

    private func send(_ command: String, _ fields: JSON) {
        plugin.send(fields.merging(["cmd":command,"window":"browser"]) { _, value in value })
    }

    private func display(_ message: String = "") {
        if first >= rows.count { first = 0 }
        var controls: [JSON] = []
        func button(_ id: String, _ title: String) {
            controls.append(["type":"button","id":id,"text":title])
        }
        if !folder.isEmpty { button("back","Back"); button("all","All Music") }
        if first > 0 { button("prev","Prev") }
        if first + pageSize < rows.count { button("next","Next") }
        let page = rows[first..<min(first + pageSize, rows.count)]
        let lines = page.map { String(($0["title"] as? String ?? "").prefix(140)) }
        send("window_controls",["controls":controls])
        send("window_lines",["lines":lines.isEmpty ? [message] : lines])
        if let index = page.firstIndex(where: { $0["folder"] as? String == selection }) {
            send("window_select",["line":index - first])
        }
    }
}
