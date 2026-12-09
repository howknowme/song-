import SwiftUI

@main
struct GlasswaveApp: App {
    @State private var server = Server()
    @State private var library = Library()
    @State private var player = Player()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(server)
                .environment(library)
                .environment(player)
                .preferredColorScheme(.dark)
                .tint(Palette.ink)
        }
    }
}

struct RootView: View {
    @Environment(Server.self) private var server
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("autoSave") private var autoSave = true
    @AppStorage("tab") private var tab = 0

    var body: some View {
        @Bindable var player = player
        TabView(selection: $tab) {
            DownloadView()
                .tabItem { Label("Скачать", systemImage: "arrow.down.circle") }
                .badge(server.jobs.filter(\.isActive).count)
                .tag(0)
            LibraryView()
                .tabItem { Label("Медиатека", systemImage: "music.note.list") }
                .tag(1)
            SettingsView()
                .tabItem { Label("Настройки", systemImage: "gearshape") }
                .tag(2)
        }
        .sheet(isPresented: $player.showFullPlayer) {
            NowPlayingView()
                .presentationDragIndicator(.hidden)
                .presentationBackground(.clear)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: player.current?.id)
        .onAppear {
            player.artworkProvider = { [weak library] track in library?.artwork(for: track) }
            server.startPolling()
            #if DEBUG
            // CI screenshots: `-previewPlayer YES` starts the library and opens the full player.
            if UserDefaults.standard.bool(forKey: "previewPlayer"), !library.tracks.isEmpty {
                player.play(library.tracks)
                player.showFullPlayer = UserDefaults.standard.bool(forKey: "previewFullPlayer")
            }
            #endif
        }
        .onChange(of: server.jobs) { _, jobs in
            if autoSave { library.autoSave(jobs: jobs, server: server) }
        }
        .onOpenURL { url in handle(url) }
        .onChange(of: scenePhase) { _, phase in
            // No polling in the background; the player keeps working offline.
            if phase == .active {
                server.reloadPending()
                server.startPolling()
                if autoSave { library.autoSave(jobs: server.jobs, server: server) }
            } else if phase == .background {
                server.stopPolling()
            }
        }
    }

    /// glasswave://add?url=https://…  (for Shortcuts and other apps)
    private func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "glasswave",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let items = comps.queryItems ?? []
        if url.host() == "pair", let link = items.first(where: { $0.name == "link" })?.value {
            server.configure(pairLink: link)
            return
        }
        guard url.host() == "add",
              let raw = items.first(where: { $0.name == "url" })?.value,
              let link = SharedConfig.firstLink(in: raw) else { return }
        let format = items.first(where: { $0.name == "format" })?.value ?? SharedConfig.format
        tab = 0
        Task { _ = await server.submitShared(link, format: format) }
    }
}
