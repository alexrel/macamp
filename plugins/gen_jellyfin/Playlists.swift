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

    func update(_ playlist: Playlist, rows: [Song], selected: Int?, action: String, name: String, song: String?) async throws {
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
            guard let song else { throw Failure("Play a song from this account first.") }
            _ = try await write(request(path + "/Items", ["ids":song, "userId":account.userID], method:"POST"))
            ids.append(song)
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

    init(_ plugin: Plugin) { self.plugin = plugin }

    func reset() {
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

    func handle(_ event: String, _ obj: JSON) {
        if event == "playlist" {
            queue = (obj["tracks"] as? [JSON] ?? []).map { $0["url"] as? String ?? "" }
            return
        }
        guard obj["window"] as? String == "jellyfin" else { return }
        if event == "window_hidden" { visible = false; confirming = nil; return }
        if event == "window_shown" { visible = true }
        guard visible, !busy else { return }
        guard let client = plugin.online else { display(); return }
        var action = obj["id"] as? String ?? ""
        if event == "window_shown" { action = "back" }
        if event == "window_click", let line = obj["line"] as? Int {
            guard (1..<1999).contains(line) else { return }
            let index = line - 1
            if list != nil {
                guard rows.indices.contains(index) else { return }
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
        let song = Entry(plugin.trackURL, scope: client.scope)?.id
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
                var note = ""
                switch action {
                case "back":
                    list = nil
                    let fresh = try await client.playlists()
                    guard client === plugin.online else { return }
                    lists = fresh
                case "open": break
                case "new", "save":
                    guard !name.isEmpty else { throw Failure("Enter a new playlist name.") }
                    let ids = action == "save" ? snapshot.compactMap { Entry($0, scope:client.scope)?.id } : []
                    guard action != "save" || (!ids.isEmpty && ids.count == snapshot.count) else {
                        throw Failure("Queue must contain only this account's songs.")
                    }
                    let created = try await client.create(name, ids: ids)
                    guard client === plugin.online else { return }
                    list = created
                    plugin.changed()
                case "rename", "add", "up", "down", "remove":
                    guard let list, canEdit else { throw Failure("Playlist is read-only.") }
                    if action == "rename" && name.isEmpty { throw Failure("Enter a playlist name.") }
                    try await client.update(list, rows: rows, selected: selected, action: action, name: name, song: song)
                    guard client === plugin.online else { return }
                    if action == "rename" { self.list = Playlist(Id:list.Id, Name:name) }
                    plugin.changed()
                case "favorite","unfavorite":
                    guard let song else { throw Failure("Play a Jellyfin song first.") }
                    try await client.favorite(song, on:action == "favorite")
                    guard client === plugin.online else { return }
                    note = action == "favorite" ? "Added to Favorites." : "Removed from Favorites."
                    plugin.changed()
                case "mix":
                    guard let song else { throw Failure("Play a Jellyfin song first.") }
                    let mix = try await client.mix(song)
                    guard !mix.isEmpty else { throw Failure("No songs found for this mix.") }
                    guard client === plugin.online else { return }
                    plugin.mix = mix
                    plugin.changed()
                    note = "Window > Jellyfin Browser > Instant Mix."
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
                display(note)
            } catch {
                guard client === plugin.online else { return }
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
                button("add","+ Song",bottom:true)
                button("up","Up",bottom:true)
                button("down","Down",bottom:true)
                button("remove","Remove",bottom:true)
            }
            lines = [list.Name + (canEdit ? "" : " (read only)")] + rows.map { $0.Name }
        } else {
            controls.append(["type":"edit","id":"name","text":""])
            button("new","New")
            button("save","Save Queue")
            button("favorite","+ Fav",bottom:true)
            button("unfavorite","- Fav",bottom:true)
            button("mix","Instant Mix",bottom:true)
            button("back","Refresh",bottom:true)
            lines = [note.isEmpty ? "Playlists  ·  Enter a name above to create" : note] + lists.map(\.Name)
        }
        if lines.count >= 2000 { lines = Array(lines.prefix(1999)) + ["More entries in the Library."] }
        send("window_controls",["controls":controls])
        // A single window update must fit in a 1 MiB line, even with multibyte titles.
        send("window_lines",["lines":lines.map { String($0.prefix(100)) }])
    }
}
