import SwiftUI

struct LibraryView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var query = ""
    @State private var sort: Sort = .recent

    enum Sort: String, CaseIterable, Identifiable {
        case recent = "Недавние", title = "Название", artist = "Артист"
        var id: String { rawValue }
    }

    private var shown: [OfflineTrack] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = q.isEmpty ? library.tracks : library.tracks.filter {
            "\($0.title) \($0.artist) \($0.album ?? "")".lowercased().contains(q)
        }
        switch sort {
        case .recent: return filtered.sorted { $0.addedAt > $1.addedAt }
        case .title: return filtered.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist: return filtered.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                let list = shown
                VStack(alignment: .leading, spacing: 16) {
                    if library.tracks.isEmpty {
                        EmptyState(symbol: "music.note.list",
                                   title: "Медиатека пуста",
                                   message: "Песни, скачанные через Glasswave, сохраняются сюда и играют без интернета.")
                    } else {
                        HStack(spacing: 10) {
                            Button { player.play(list) } label: {
                                Label("Слушать", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 46)
                            }
                            .newYear(.ball(.champagne), .leading(30))
                            .newYear(.icicle, .trailing(34))
                            Button { player.play(list.shuffled()) } label: {
                                Label("Перемешать", systemImage: "shuffle").frame(maxWidth: .infinity, minHeight: 46)
                            }
                            .newYear(.branch(right: false), .trailing(10))
                            .newYear(.star, .leading(36))
                        }
                        .font(.body.weight(.semibold))
                        .buttonStyle(GlassButtonStyle())
                        .disabled(list.isEmpty)

                        Text("\(Plural.tracks(library.tracks.count)) · \(Format.bytes(library.totalBytes)) · доступно офлайн")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        if list.isEmpty {
                            EmptyState(symbol: "magnifyingglass", title: "Ничего не найдено", message: "Попробуйте другое название или имя артиста.")
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { i, track in
                                    if i > 0 { Divider().overlay(Palette.hairline).padding(.leading, 68) }
                                    OfflineRow(track: track, isCurrent: player.current?.id == track.id, isPlaying: player.isPlaying)
                                        .contentShape(Rectangle())
                                        .onTapGesture { player.play(list, startAt: i) }
                                        .contextMenu {
                                            Button { player.play(list, startAt: i) } label: { Label("Слушать", systemImage: "play") }
                                            Button(role: .destructive) {
                                                player.remove(track.id)
                                                library.delete(track)
                                            } label: { Label("Удалить с iPhone", systemImage: "trash") }
                                        }
                                }
                            }
                            .padding(.vertical, 4)
                            .glass(cornerRadius: 20)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
            .navigationTitle("Медиатека")
            .searchable(text: $query, prompt: "Песни, артисты")
            .toolbar {
                if !library.tracks.isEmpty {
                    Menu {
                        Picker("Сортировка", selection: $sort) {
                            ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("Сортировка")
                }
            }
            .screen()
        }
    }
}

struct OfflineRow: View {
    let track: OfflineTrack
    let isCurrent: Bool
    let isPlaying: Bool
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: 12) {
            Artwork(image: library.artwork(for: track), size: 46, radius: 8)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.45))
                        Image(systemName: isPlaying ? "waveform" : "pause.fill")
                            .font(.callout.weight(.semibold))
                            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.body.weight(isCurrent ? .semibold : .regular)).lineLimit(1)
                Text(track.artist.isEmpty ? "Неизвестный артист" : track.artist)
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(Format.duration(track.duration)).font(.footnote.monospacedDigit()).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.ink)
            .glass(cornerRadius: 16, interactive: true)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
