import SwiftUI
import UniformTypeIdentifiers

@main
struct MorphHostApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @State private var folder: URL?
    @State private var games: [ScannedGame] = []
    @State private var address: String?
    @State private var message = "Choose the folder that holds your game files."
    @State private var picking = false
    private let server = LibraryServer()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Library host").font(.title2).bold()
            Text(message).font(.callout).foregroundStyle(.secondary)
            Button("Choose game folder") { picking = true }
            if !games.isEmpty { Text("\(games.count) games found") }
            Button(address == nil ? "Start sharing" : "Refresh sharing") { startSharing() }
                .disabled(games.isEmpty)
            if let address {
                Text("Type this address on the TV (Connect phone):").font(.footnote)
                Text(address).font(.footnote.monospaced()).textSelection(.enabled)
                Text("Keep this app open with the screen on while a game loads.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            Spacer()
        }
        .padding()
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { choose(url) }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func choose(_ url: URL) {
        server.stop()                      // never serve files after their folder access is released
        address = nil
        folder?.stopAccessingSecurityScopedResource()
        guard url.startAccessingSecurityScopedResource() else { message = "Could not open that folder."; return }
        folder = url
        games = LibraryScanner.scan(root: url)
        message = games.isEmpty ? "No supported games found in that folder." : "Ready."
    }

    private func startSharing() {
        guard let host = NetworkInfo.wifiIPv4() else {
            message = "No home Wi-Fi address found. Connect to Wi-Fi first."; return
        }
        do {
            try server.start(games: games, baseHost: host)
            address = server.catalogURL(host: host)
            UIApplication.shared.isIdleTimerDisabled = true
            message = "Sharing."
        } catch { message = "Could not start sharing: \(error.localizedDescription)" }
    }
}
