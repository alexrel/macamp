import SwiftUI

/// Preferences ▸ Library ▸ Media Servers. Uses the same property sheet and controls as Subsonic.
struct JellyfinPrefsGroup: View {
    @ObservedObject private var library = JellyfinLibrary.shared
    @State private var server = UserDefaults.standard.string(forKey: "JellyfinServer") ?? ""
    @State private var user = ""
    @State private var password = ""
    @State private var status = ""
    @State private var task: Task<Void, Never>?
    @State private var removing = false

    var body: some View {
        Win32GroupBox("Jellyfin") {
            VStack(alignment: .leading, spacing: 5) {
                if let account = library.account {
                    note("\(account.name) on \(account.server.absoluteString)")
                    HStack(spacing: 6) {
                        Win32Button("Open Library", width: nil) {
                            PreferencesWindow.sharedController?.close()
                            PlayerCoordinator.shared.showLibraryWindow(at: .jellyfinMusic)
                        }
                        Win32Button("Disconnect", width: nil) { disconnect() }
                    }
                } else {
                    HStack(spacing: 5) {
                        label("Server:")
                        Win32TextField("https://server:8096", text: $server)
                    }
                    .disabled(task != nil)
                    HStack(spacing: 5) {
                        label("User:")
                        Win32TextField(text: $user)
                        label("Password:")
                        Win32TextField(text: $password, secure: true)
                    }
                    .disabled(task != nil)
                    HStack(spacing: 6) {
                        if task == nil {
                            Win32Button("Quick Connect", width: nil) { connect(quick: true) }
                            Win32Button("Sign in", width: nil) { connect(quick: false) }
                                .disabled(user.trimmingCharacters(in: .whitespaces).isEmpty)
                        } else if !removing {
                            Win32Button("Cancel", width: nil) { task?.cancel() }
                        }
                    }
                    .disabled(server.trimmingCharacters(in: .whitespaces).isEmpty)
                    if status.isEmpty { note("Use Quick Connect from a signed-in device or enter your username and password. MacAmp saves the session in Keychain.") }
                }
                if !status.isEmpty { note(status) }
            }
        }
        .onDisappear { task?.cancel(); password = "" }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize(horizontal: false, vertical: true)
    }

    private func connect(quick: Bool) {
        guard task == nil else { return }
        let credentials = quick ? nil : (user: user.trimmingCharacters(in: .whitespaces), password: password)
        password = ""
        status = "Connecting..."
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let client = try await JellyfinClient.signIn(server: server, credentials: credentials) { code in
                    status = "Enter \(code) in Jellyfin under Profile > Quick Connect."
                }
                do {
                    try Task.checkCancellation()
                    try library.connect(client)
                } catch {
                    try? await client.logout()
                    throw error
                }
                server = client.account.server.absoluteString
                UserDefaults.standard.set(server, forKey: "JellyfinServer")
                status = ""
            } catch {
                status = Task.isCancelled ? "" : error.localizedDescription
            }
        }
    }

    private func disconnect() {
        guard task == nil else { return }
        removing = true
        status = "Disconnecting..."
        task = Task { @MainActor in
            defer { removing = false; task = nil }
            do {
                try await library.disconnect()
                status = ""
            } catch { status = error.localizedDescription }
        }
    }
}
