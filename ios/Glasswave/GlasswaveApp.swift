import OSLog
import SwiftUI

let appLog = Logger(subsystem: "app.glasswave.ios", category: "app")

@main
struct GlasswaveApp: App {
    @State private var server = Server()
    @State private var library = Library()
    @State private var player = Player()
    @State private var phone = PhoneDownloader()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(server)
                .environment(library)
                .environment(player)
                .environment(phone)
                .preferredColorScheme(.dark)
                .tint(Palette.ink)
        }
    }
}

struct RootView: View {
    @Environment(Server.self) private var server
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(PhoneDownloader.self) private var phone
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("downloadOn", store: SharedConfig.defaults) private var downloadOn = PhoneDownloader.Destination.phone.rawValue
    @AppStorage("autoSave") private var autoSave = true
    @AppStorage("tab") private var tab = 0

    var body: some View {
        @Bindable var player = player
        TabView(selection: $tab) {
            DownloadView()
                .tabItem { Label("Скачать", systemImage: "arrow.down.circle") }
                .badge(server.jobs.filter(\.isActive).count + phone.jobs.filter(\.isActive).count)
                .tag(0)
            LibraryView()
                .tabItem { Label("Медиатека", systemImage: "music.note.list") }
                .tag(1)
            SettingsView()
                .tabItem { Label("Настройки", systemImage: "gearshape") }
                .tag(2)
        }
        .overlay { NYGarlandOverlay(tab: tab) }
        .sheet(isPresented: $player.showFullPlayer) {
            NowPlayingView()
                .presentationDragIndicator(.hidden)
                .presentationBackground(.clear)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: player.current?.id)
        .onAppear {
            player.artworkProvider = { [weak library] track in library?.artwork(for: track) }
            phone.library = library
            phone.resumeInterrupted()
            server.startPolling()
            processPending()
            #if DEBUG
            // CI screenshots: `-previewPlayer YES` starts the library and opens the full player.
            if UserDefaults.standard.bool(forKey: "previewPlayer"), !library.tracks.isEmpty {
                player.play(library.tracks)
                player.showFullPlayer = UserDefaults.standard.bool(forKey: "previewFullPlayer")
            }
            // CI: `-debugOpenURL glasswave://…` behaves as if the link was opened from another app.
            if let link = UserDefaults.standard.string(forKey: "debugOpenURL"), let url = URL(string: link) {
                handle(url)
            }
            #endif
        }
        .onChange(of: server.status) { _, status in
            if status == .online, server.pendingCount > 0 { processPending() }
        }
        .onChange(of: server.jobs) { _, jobs in
            if autoSave { library.autoSave(jobs: jobs, server: server) }
        }
        .onOpenURL { url in handle(url) }
        .onChange(of: scenePhase) { _, phase in
            // No polling in the background; the player keeps working offline.
            if phase == .active {
                processPending()
                server.startPolling()
                if autoSave { library.autoSave(jobs: server.jobs, server: server) }
            } else if phase == .background {
                server.stopPolling()
            }
        }
    }

    /// glasswave://add?url=https://…  (for Shortcuts and other apps)
    private func handle(_ url: URL) {
        appLog.notice("open url: \(url.absoluteString, privacy: .public)")
        guard url.scheme?.lowercased() == "glasswave",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let items = comps.queryItems ?? []
        if url.host() == "pending" {
            tab = 0
            processPending()
            return
        }
        if url.host() == "pair", let link = items.first(where: { $0.name == "link" })?.value {
            server.configure(pairLink: link)
            return
        }
        guard url.host() == "add",
              let raw = items.first(where: { $0.name == "url" })?.value,
              let link = SharedConfig.firstLink(in: raw) else { return }
        let format = items.first(where: { $0.name == "format" })?.value ?? SharedConfig.format
        tab = 0
        Task {
            do {
                let dest = try await phone.submit(link, format: format, server: server, prefer: preferred)
                appLog.notice("shared link → \(dest.rawValue, privacy: .public)")
            } catch {
                appLog.error("shared link failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private var preferred: PhoneDownloader.Destination {
        PhoneDownloader.Destination(rawValue: downloadOn) ?? .phone
    }

    /// Links shared from other apps (Share → Glasswave) wait in a shared queue until the app opens.
    private func processPending() {
        let queue = SharedConfig.pending
        server.reloadPending()
        guard !queue.isEmpty else { return }
        SharedConfig.setPending([])
        server.reloadPending()
        Task {
            for item in queue {
                _ = try? await phone.submit(item.url, format: item.format, server: server, prefer: preferred)
            }
            server.reloadPending()
        }
    }
}
