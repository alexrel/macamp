import Foundation

extension Jellyfin {
    private static let uncertain = Failure("Change unverified. Refresh before retrying.")
    private static let stale = Failure("Playlist changed. Reopen it before editing.")

    private func write(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        do { return try await data(request) }
        catch { throw Self.uncertain }
    }

    private func list(_ id: String) async throws -> Playlist {
        let result: Playlist = try await json(request("Items/\(id)", ["userId": account.userID]))
        guard itemID(result.Id) == id else { throw Self.stale }
        return result
    }

    func editable(_ id: String) async throws -> Bool {
        struct Permission: Decodable { let CanEdit: Bool }
        guard let user = itemID(account.userID), itemID(id) == id else { return false }
        let permission: Permission = try await json(request("Playlists/\(id)/Users/\(user)"))
        return permission.CanEdit
    }

    func create(_ name: String, ids: [String]) async throws -> Playlist {
        struct Created: Decodable { let Id: String }
        let body: JSON = ["Name":name, "Ids":ids, "MediaType":"Audio", "IsPublic":false]
        let data = try await write(request("Playlists", body: body))
        guard let row = try? JSONDecoder().decode(Created.self, from:data), let id = itemID(row.Id),
              let fresh = try? await list(id), fresh.Name == name,
              let songs = try? await entries(id), songs.map({ itemID($0.Id) }) == ids.map(Optional.some) else {
            throw Self.uncertain
        }
        return fresh
    }

    func update(_ playlist: Playlist, rows: [Song], selected: Int?, action: String, name: String, additions: [String]) async throws {
        guard let id = itemID(playlist.Id), try await editable(id) else { throw Failure("This playlist is read-only.") }
        guard try await list(id).Name == playlist.Name else { throw Self.stale }
        let path = "Playlists/\(id)"
        if action == "rename" {
            guard name != playlist.Name else { return }
            _ = try await write(request(path, body:["Name": name]))
            guard let fresh = try? await list(id), fresh.Name == name else { throw Self.uncertain }
            return
        }
        let before = try await entries(id)
        guard before.map(\.Id) == rows.map(\.Id), before.map(\.PlaylistItemId) == rows.map(\.PlaylistItemId) else {
            throw Self.stale
        }
        var expected = rows
        var ids = rows.map { itemID($0.Id) }
        if action == "add" {
            guard !additions.isEmpty else { throw Failure("Select songs in the Playlist Editor first.") }
            _ = try await write(request(path + "/Items", ["ids":additions.joined(separator:","), "userId":account.userID], method:"POST"))
            ids += additions.map(Optional.some)
        } else {
            guard let i = selected, rows.indices.contains(i),
                  let key = rows[i].PlaylistItemId.flatMap(itemID),
                  rows.filter({ $0.PlaylistItemId.flatMap(itemID) == key }).count == 1 else {
                throw Failure("Select an entry with a unique Jellyfin ID.")
            }
            let moved = expected.remove(at:i)
            if action == "remove" {
                _ = try await write(request(path + "/Items", ["entryIds":key], method:"DELETE"))
            } else {
                let to = i + (action == "up" ? -1 : 1)
                guard ["up","down"].contains(action), rows.indices.contains(to) else { return }
                expected.insert(moved, at:to)
                _ = try await write(request(path + "/Items/\(key)/Move/\(to)", method:"POST"))
            }
            ids = expected.map { itemID($0.Id) }
        }
        guard let after = try? await entries(id), after.map({ itemID($0.Id) }) == ids,
              action == "add" || after.map(\.PlaylistItemId) == expected.map(\.PlaylistItemId) else { throw Self.uncertain }
    }

    func favorite(_ id: String, on: Bool) async throws {
        struct UserData: Decodable { let IsFavorite: Bool }
        let user = ["userId":account.userID]
        _ = try await write(request("UserFavoriteItems/\(id)", user, method:on ? "POST" : "DELETE"))
        let data: UserData? = try? await json(request("UserItems/\(id)/UserData", user))
        guard data?.IsFavorite == on else { throw Self.uncertain }
    }
}

@MainActor
final class Editor {
    /// `library`: also on songs in the Jellyfin section of the Library (MacAmp 0.21)
    static let menu: [[String: Any]] = [
        ["id":"add", "title":"Add to Jellyfin Playlist...", "library":true],
        ["id":"favorite", "title":"Add to Jellyfin Favorites", "library":true],
        ["id":"unfavorite", "title":"Remove from Jellyfin Favorites", "library":true],
        ["id":"mix", "title":"Enqueue Jellyfin Instant Mix", "library":true]
    ]
    private unowned let plugin: Plugin
    private var lists: [Playlist] = []
    private var list: Playlist?
    private var rows: [Song] = []
    private var selected: Int?
    private var canEdit = false
    private var confirming: Int?
    private var busy = false
    private var visible = false
    private var queue: [String] = []
    private var additions: [String] = []

    init(_ plugin: Plugin) { self.plugin = plugin }

    func reset() {
        additions = []
        lists = []
        list = nil
        rows = []
        selected = nil
        confirming = nil
        canEdit = false
        busy = false
        if visible { display() }
    }

    func connected() {
        if visible { handle("window_shown", ["window":"jellyfin"]) }
    }

    private func message(_ text: String) {
        plugin.send(["cmd":"status", "text":text])
    }

    private func menuClick(_ obj: JSON) {
        guard let action = obj["id"] as? String, Self.menu.contains(where: { $0["id"] as? String == action }) else { return }
        guard let client = plugin.online else { message("Connect to Jellyfin first."); return }
        guard !busy else { message("Jellyfin is busy. Try again shortly."); return }
        let urls = (obj["tracks"] as? [JSON] ?? []).map { $0["url"] as? String ?? "" }
        guard let ids = Entry.ids(urls, scope: client.scope) else {
            message("Select only songs from this Jellyfin account.")
            return
        }
        if action == "add" {
            additions = ids
            send("window_show", [:])
            if visible { handle("window_shown", ["window":"jellyfin"]) }
            return
        }
        busy = true
        Task {
            defer { if client === plugin.online { busy = false } }
            do {
                if action == "mix" {
                    guard ids.count == 1 else { throw Failure("Select one Jellyfin song for Instant Mix.") }
                    let mix = try await client.mix(ids[0])
                    guard client === plugin.online else { return }
                    guard !mix.isEmpty else { throw Failure("No songs found for this mix.") }
                    for track in mix { plugin.send(track.fields.merging(["cmd":"enqueue"]) { _, value in value }) }
                    message("Jellyfin Instant Mix: \(mix.count) songs added.")
                    return
                }
                let favorite = action == "favorite"
                var seen = Set<String>()
                for id in ids where seen.insert(id).inserted {
                    guard client === plugin.online else { return }
                    try await client.favorite(id, on: favorite)
                }
                guard client === plugin.online else { return }
                plugin.changed()
                message(favorite ? "Added to Jellyfin Favorites." : "Removed from Jellyfin Favorites.")
            } catch {
                guard client === plugin.online else { return }
                if action != "mix" { plugin.changed() }
                message(Failure.describe(error))
            }
        }
    }

    func handle(_ event: String, _ obj: JSON) {
        if event == "menu_click" { menuClick(obj); return }
        if event == "playlist" {
            queue = (obj["tracks"] as? [JSON] ?? []).map { $0["url"] as? String ?? "" }
            return
        }
        guard obj["window"] as? String == "jellyfin" else { return }
        if event == "window_hidden" { visible = false; confirming = nil; additions = []; return }
        if event == "window_shown" { visible = true }
        guard visible, !busy else { return }
        guard let client = plugin.online else { display(); return }
        var action = obj["id"] as? String ?? ""
        if event == "window_shown" { action = "back" }
        if event == "window_click", let line = obj["line"] as? Int {
            guard (1..<1999).contains(line) else { return }
            let index = line - 1
            if list != nil {
                guard canEdit, additions.isEmpty, rows.indices.contains(index) else { return }
                selected = index
                confirming = nil
                send("window_select", ["line":line])
                send("window_set", ["id":"remove","text":"Remove"])
                return
            }
            guard lists.indices.contains(index) else { return }
            action = "open"
            list = lists[index]
        }
        let name = ((obj["values"] as? JSON)?["name"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        if action == "cancel" { additions = []; action = "back" }
        let pending = additions
        let snapshot = queue
        if action == "remove", let selected, confirming != selected {
            confirming = selected
            send("window_set", ["id":"remove","text":"Confirm"])
            return
        }
        confirming = nil
        busy = true
        Task {
            defer { if client === plugin.online { busy = false } }
            do {
                switch action {
                case "back":
                    list = nil
                    let fresh = try await client.playlists()
                    guard client === plugin.online else { return }
                    lists = fresh
                case "open": break
                case "new", "save":
                    guard !name.isEmpty else { throw Failure("Enter a new playlist name.") }
                    guard let ids = action == "save" ? Entry.ids(snapshot, scope:client.scope) : pending else {
                        throw Failure("Queue must contain only this account's songs.")
                    }
                    let created = try await client.create(name, ids: ids)
                    guard client === plugin.online else { return }
                    list = created
                    additions = []
                    plugin.changed()
                case "rename", "add", "up", "down", "remove":
                    guard let list, canEdit else { throw Failure("Playlist is read-only.") }
                    if action == "rename" && name.isEmpty { throw Failure("Enter a playlist name.") }
                    try await client.update(list, rows: rows, selected: selected, action: action, name: name, additions: pending)
                    guard client === plugin.online else { return }
                    if action == "add" { additions = [] }
                    if action == "rename" { self.list = Playlist(Id:list.Id, Name:name) }
                    plugin.changed()
                default: return
                }
                guard client === plugin.online else { return }
                selected = nil
                if let list, let id = itemID(list.Id) {
                    let fresh = try await client.entries(id)
                    let editable = (try? await client.editable(id)) == true
                    guard client === plugin.online else { return }
                    rows = fresh
                    canEdit = editable
                }
                display()
            } catch {
                guard client === plugin.online else { return }
                additions = []
                if list != nil {
                    list = nil
                    rows = []
                    let fresh = (try? await client.playlists()) ?? []
                    guard client === plugin.online else { return }
                    lists = fresh
                }
                display(Failure.describe(error))
            }
        }
    }

    private func send(_ command: String, _ fields: JSON) {
        plugin.send(fields.merging(["cmd":command,"window":"jellyfin"]) { _, value in value })
    }

    private func display(_ note: String = "") {
        guard visible else { return }
        var controls: [JSON] = []
        func button(_ key: String, _ text: String, bottom: Bool = false) {
            controls.append(["type":"button","id":key,"text":text,"bar":bottom ? "bottom" : "top"])
        }
        var lines: [String]
        if plugin.online == nil {
            button("back","Refresh")
            lines = ["Connect to Jellyfin in Configure."]
        } else if let list {
            button("back","Back")
            if canEdit {
                controls.append(["type":"edit","id":"name","text":String(list.Name.prefix(200))])
                button("rename","Rename")
                if additions.isEmpty {
                    button("up","Up",bottom:true)
                    button("down","Down",bottom:true)
                    button("remove","Remove",bottom:true)
                } else {
                    button("add","Add \(additions.count)",bottom:true)
                    button("cancel","Cancel",bottom:true)
                }
            }
            lines = [list.Name + (canEdit ? "" : " (read only)")] + rows.map { $0.Name }
        } else {
            controls.append(["type":"edit","id":"name","text":""])
            button("new","New")
            if additions.isEmpty {
                button("save","Save Queue")
                button("back","Refresh",bottom:true)
                lines = [note.isEmpty ? "Playlists  ·  Enter a name above to create" : note]
            } else {
                button("cancel","Cancel")
                lines = ["Choose a playlist for \(additions.count) selected, or create one"]
            }
            lines += lists.map(\.Name)
        }
        if lines.count >= 2000 { lines = Array(lines.prefix(1999)) + ["More entries in the Library."] }
        send("window_controls",["controls":controls])
        // A single window update must fit in a 1 MiB line, even with multibyte titles.
        send("window_lines",["lines":lines.map { String($0.prefix(100)) }])
    }
}
