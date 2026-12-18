import SwiftUI

/// Library ▸ Plex (MacAmp's own group): signing in to the user's Plex account, in the browser
struct PlexPrefsGroup: View {
    @ObservedObject private var plex = PlexLibrary.shared

    var body: some View {
        Win32GroupBox("Plex Media Server") {
            VStack(alignment: .leading, spacing: 4) {
                Text("The music on your Plex server. Sign in opens plex.tv in your browser; MacAmp never sees your password, and its token is kept in the Keychain. When signed in, Library shows a Plex section; tracks are read from the server as they play, at home or away.")
                    .font(.system(size: 10)).foregroundColor(Win32Colors.secondaryText).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if plex.signingIn {
                        Win32Button("Cancel", width: nil) { plex.cancelSignIn() }
                    } else {
                        Win32Button("Sign in...", width: nil) { plex.signIn() }
                        Win32Button("Sign out", width: nil) { plex.signOut() }
                            .disabled(!plex.isConfigured)
                    }
                    Text(plex.status).font(.system(size: 10)).foregroundColor(Win32Colors.text).lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}
