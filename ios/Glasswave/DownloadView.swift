import SwiftUI

struct DownloadView: View {
    @Environment(Server.self) private var server
    @AppStorage(SharedConfig.Key.format, store: SharedConfig.defaults) private var format = "m4a"
    @State private var link = ""
    @State private var sending = false
    @State private var message: String?
    @State private var path: [String] = []
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !server.isConfigured {
                        ConnectCard()
                    } else {
                        linkField
                        Picker("Формат", selection: $format) {
                            ForEach(AudioFormat.all) { Text($0.label).tag($0.id) }
                        }
                        .pickerStyle(.segmented)

                        if server.pendingCount > 0 {
                            Label("Ждут отправки на компьютер: \(server.pendingCount). Отправятся сами, когда он будет на связи.",
                                  systemImage: "tray.and.arrow.up")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if let message {
                            Label(message, systemImage: "exclamationmark.circle")
                                .font(.footnote)
                                .foregroundStyle(Palette.warning)
                        } else if case .offline(let reason) = server.status {
                            Label(reason, systemImage: "wifi.slash")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("YouTube, YouTube Music, SoundCloud, Bandcamp, VK и сотни других сайтов. Готовые песни сохраняются в iPhone и играют без интернета.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        if server.jobs.isEmpty {
                            EmptyState(symbol: "arrow.down",
                                       title: "Здесь появятся загрузки",
                                       message: "Скопируйте ссылку на песню или плейлист и нажмите кнопку вставки.")
                        } else {
                            LazyVStack(spacing: 10) {
                                ForEach(server.jobs) { job in
                                    JobRow(job: job)
                                        .contentShape(Rectangle())
                                        .onTapGesture { if !job.tracks.isEmpty { path.append(job.id) } }
                                }
                            }
                            .padding(.top, 8)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await server.refresh() }
            .navigationTitle("Скачать")
            .navigationDestination(for: String.self) { JobDetailView(jobID: $0) }
            .screen()
        }
    }

    private var linkField: some View {
        HStack(spacing: 10) {
            Image(systemName: "link").foregroundStyle(.secondary)
            TextField("Ссылка на трек или плейлист", text: $link)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .focused($focused)
                .onSubmit(send)
            if link.isEmpty {
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Task { @MainActor in
                        link = text
                        send()
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .tint(.white.opacity(0.18))
            } else {
                Button(action: send) {
                    Group {
                        if sending { ProgressView().tint(Palette.base) } else { Image(systemName: "arrow.down").fontWeight(.semibold) }
                    }
                    .foregroundStyle(Palette.base)
                    .frame(width: 40, height: 40)
                    .background(Palette.ink, in: Circle())
                }
                .disabled(sending)
                .accessibilityLabel("Скачать")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 7)
        .frame(minHeight: 54)
        .glass(cornerRadius: 27)
    }

    private func send() {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !sending else { return }
        sending = true
        message = nil
        Task {
            defer { sending = false }
            do {
                try await server.add(url: url, format: format)
                link = ""
                focused = false
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                message = Server.describe(error)
            }
        }
    }
}

struct JobRow: View {
    let job: Job
    @Environment(Server.self) private var server
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: 13) {
            Artwork(remote: job.thumb, size: 54, radius: 11)
                .background(alignment: .topTrailing) {
                    if job.isPlaylist {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(.white.opacity(0.12))
                            .frame(width: 54, height: 54)
                            .offset(x: 4, y: -4)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(job.displayTitle).font(.body.weight(.semibold)).lineLimit(1)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(subtitleColor)
                    .lineLimit(job.status == "error" ? 3 : 1)
                if job.isActive && !job.tracks.isEmpty {
                    ProgressView(value: job.progress)
                        .tint(Palette.ink)
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 6)
            trailing
        }
        .padding(11)
        .glass(cornerRadius: 20)
    }

    private var savedCount: Int { job.doneTracks.filter { library.contains($0.id) }.count }

    private var subtitle: String {
        if job.status == "done" && job.error == nil {
            let done = job.doneTracks.count
            if done > 0 && savedCount == done { return job.isPlaylist ? "На iPhone · \(Plural.tracks(done))" : "На iPhone · доступно офлайн" }
            if job.doneTracks.contains(where: { library.saving[$0.id] != nil }) { return "Сохраняю на iPhone…" }
        }
        if job.status == "downloading", job.isPlaylist,
           let cur = job.tracks.first(where: { $0.status == "downloading" || $0.status == "converting" }) {
            return "\(job.statusText) · \(cur.displayTitle)"
        }
        if let artist = job.artist, !artist.isEmpty, job.status == "done", job.error == nil, !job.isPlaylist {
            return artist
        }
        return job.statusText
    }

    private var subtitleColor: Color {
        if job.status == "error" || (job.status == "done" && job.error != nil) { return Palette.warning }
        if job.status == "done" && savedCount == job.doneTracks.count && savedCount > 0 { return Palette.success }
        return .secondary
    }

    @ViewBuilder
    private var trailing: some View {
        if job.isActive {
            Button {
                Task { try? await server.perform("cancel", job: job.id) }
            } label: {
                ZStack {
                    ProgressRing(progress: job.progress, indeterminate: job.tracks.isEmpty)
                    RoundedRectangle(cornerRadius: 2).fill(Palette.ink).frame(width: 9, height: 9)
                }
                .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Остановить загрузку")
        } else if job.status == "error" || job.status == "cancelled" {
            Button("Повторить") { Task { try? await server.perform("retry", job: job.id) } }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        } else if job.status == "done" {
            let saving = job.doneTracks.compactMap { library.saving[$0.id] }
            if !saving.isEmpty {
                ProgressRing(progress: saving.reduce(0, +) / Double(saving.count)).frame(width: 44, height: 44)
            } else if savedCount < job.doneTracks.count {
                Button {
                    for t in job.doneTracks { Task { await library.save(t, job: job, server: server) } }
                } label: {
                    Image(systemName: "arrow.down.to.line")
                        .fontWeight(.semibold)
                        .frame(width: 40, height: 40)
                        .glass(cornerRadius: 20, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Сохранить на iPhone")
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Palette.success)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("Сохранено на iPhone")
            }
        }
    }
}

struct JobDetailView: View {
    let jobID: String
    @Environment(Server.self) private var server
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    private var job: Job? { server.jobs.first { $0.id == jobID } }

    var body: some View {
        ScrollView {
            if let job {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 16) {
                        Artwork(remote: job.thumb, size: 104, radius: 16)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.displayTitle).font(.title3.weight(.bold)).lineLimit(3)
                            if let artist = job.artist, !artist.isEmpty {
                                Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(job.statusText).font(.footnote).foregroundStyle(.secondary)
                        }
                    }

                    actions(job)

                    VStack(spacing: 0) {
                        ForEach(Array(job.tracks.enumerated()), id: \.element.id) { i, track in
                            if i > 0 { Divider().overlay(Palette.hairline).padding(.leading, 66) }
                            TrackRow(track: track, job: job)
                                .contentShape(Rectangle())
                                .onTapGesture { play(track, in: job) }
                        }
                    }
                    .padding(.vertical, 4)
                    .glass(cornerRadius: 20)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
        }
        .navigationTitle(job?.isPlaylist == true ? "Плейлист" : "Трек")
        .navigationBarTitleDisplayMode(.inline)
        .screen()
        .confirmationDialog("Удалить файлы этой загрузки с компьютера?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить с компьютера", role: .destructive) {
                Task { try? await server.perform("delete", job: jobID, deleteFiles: true); dismiss() }
            }
        } message: {
            Text("Песни, уже сохранённые на iPhone, останутся.")
        }
        .onChange(of: job == nil) { _, gone in if gone { dismiss() } }
    }

    @ViewBuilder
    private func actions(_ job: Job) -> some View {
        let missing = job.doneTracks.filter { !library.contains($0.id) }
        let offline = job.tracks.compactMap { library.track($0.id) }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !offline.isEmpty {
                    Button { player.play(offline) } label: { Label("Слушать", systemImage: "play.fill") }
                    Button { player.play(offline.shuffled()) } label: { Label("Перемешать", systemImage: "shuffle") }
                }
                if !missing.isEmpty {
                    Button {
                        for t in missing { Task { await library.save(t, job: job, server: server) } }
                    } label: { Label("На iPhone", systemImage: "arrow.down.to.line") }
                }
                if job.isActive {
                    Button { Task { try? await server.perform("cancel", job: job.id) } } label: { Label("Остановить", systemImage: "stop.fill") }
                } else if job.status != "done" || job.doneTracks.count < job.tracks.count {
                    Button { Task { try? await server.perform("retry", job: job.id) } } label: { Label("Докачать", systemImage: "arrow.clockwise") }
                }
                Menu {
                    Button("Убрать из списка") { Task { try? await server.perform("delete", job: job.id); dismiss() } }
                    Button("Удалить с компьютера…", role: .destructive) { confirmDelete = true }
                } label: {
                    Label("Ещё", systemImage: "ellipsis")
                }
            }
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .scrollClipDisabled()
    }

    private func play(_ track: Track, in job: Job) {
        let offline = job.tracks.compactMap { library.track($0.id) }
        if let i = offline.firstIndex(where: { $0.id == track.id }) {
            player.play(offline, startAt: i)
            player.showFullPlayer = true
        } else if track.status == "done" {
            Task { await library.save(track, job: job, server: server) }
        }
    }
}

struct TrackRow: View {
    let track: Track
    let job: Job
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    var body: some View {
        let offline = library.track(track.id)
        HStack(spacing: 12) {
            Artwork(image: offline.flatMap { library.artwork(for: $0) }, remote: track.thumb, size: 44, radius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle)
                    .font(.body.weight(player.current?.id == track.id ? .bold : .regular))
                    .lineLimit(1)
                Text(status(offline: offline != nil))
                    .font(.footnote)
                    .foregroundStyle(track.status == "error" || library.failed[track.id] != nil ? Palette.warning : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(Format.duration(track.duration)).font(.footnote.monospacedDigit()).foregroundStyle(.tertiary)
            Group {
                if let p = library.saving[track.id] {
                    ProgressRing(progress: p, size: 22)
                } else if offline != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.success)
                } else if track.status == "done" {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                } else {
                    Color.clear
                }
            }
            .frame(width: 24)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func status(offline: Bool) -> String {
        if let err = library.failed[track.id] { return err }
        if offline { return track.artist?.isEmpty == false ? track.artist! : "На iPhone" }
        switch track.status {
        case "queued": return "В очереди"
        case "downloading": return "Загрузка \(Int((track.progress ?? 0) * 100))%"
        case "converting": return "Конвертация…"
        case "done": return "На компьютере · нажмите, чтобы сохранить"
        case "cancelled": return "Остановлено"
        default: return track.error ?? "Ошибка"
        }
    }
}
