import SwiftUI

/// A download running on the iPhone itself.
struct PhoneJobRow: View {
    let job: PhoneJob
    @Environment(PhoneDownloader.self) private var phone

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
                Text(job.status == .resolving ? "Читаю ссылку…" : job.title)
                    .font(.body.weight(.semibold)).lineLimit(1)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(color)
                    .lineLimit(job.status == .failed ? 3 : 1)
                if job.isActive && !job.tracks.isEmpty {
                    ProgressView(value: job.progress).tint(Palette.ink).padding(.top, 4)
                }
            }
            Spacer(minLength: 6)
            trailing
        }
        .padding(11)
        .glass(cornerRadius: 20)
    }

    private var subtitle: String {
        switch job.status {
        case .resolving: return job.link
        case .downloading:
            if job.isPlaylist {
                let cur = job.tracks.first { $0.status == .downloading }
                return "\(job.doneCount) из \(Plural.tracks(job.tracks.count))" + (cur.map { " · \($0.item.title)" } ?? "")
            }
            return "Скачиваю на iPhone · \(Int(job.progress * 100))%"
        case .done:
            if let error = job.error { return error }
            return job.isPlaylist ? "На iPhone · \(Plural.tracks(job.doneCount))" : "На iPhone · доступно офлайн"
        case .cancelled: return "Остановлено"
        case .failed: return job.error ?? "Не получилось"
        }
    }

    private var color: Color {
        switch job.status {
        case .failed: return Palette.warning
        case .done: return job.error == nil ? Palette.success : Palette.warning
        default: return .secondary
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if job.isActive {
            Button { phone.cancel(job.id) } label: {
                ZStack {
                    ProgressRing(progress: job.progress, indeterminate: job.tracks.isEmpty)
                    RoundedRectangle(cornerRadius: 2).fill(Palette.ink).frame(width: 9, height: 9)
                }
                .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Остановить загрузку")
        } else if job.status == .failed || job.status == .cancelled || (job.status == .done && job.failedCount > 0) {
            Button("Повторить") { phone.retry(job.id) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        } else if job.status == .done {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(Palette.success)
                .frame(width: 44, height: 44)
                .accessibilityLabel("Сохранено на iPhone")
        }
    }
}

struct PhoneJobDetailView: View {
    let jobID: String
    @Environment(PhoneDownloader.self) private var phone
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    private var job: PhoneJob? { phone.jobs.first { $0.id == jobID } }

    var body: some View {
        ScrollView {
            if let job {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 16) {
                        Artwork(remote: job.thumb, size: 104, radius: 16)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.title).font(.title3.weight(.bold)).lineLimit(3)
                            if !job.artist.isEmpty {
                                Text(job.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text("\(Plural.tracks(job.tracks.count)) · на iPhone \(job.doneCount)")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }

                    let offline = job.tracks.compactMap { library.track($0.id) }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            if !offline.isEmpty {
                                Button { player.play(offline) } label: { Label("Слушать", systemImage: "play.fill") }
                                Button { player.play(offline.shuffled()) } label: { Label("Перемешать", systemImage: "shuffle") }
                            }
                            if job.isActive {
                                Button { phone.cancel(job.id) } label: { Label("Остановить", systemImage: "stop.fill") }
                            } else if job.doneCount < job.tracks.count {
                                Button { phone.retry(job.id) } label: { Label("Докачать", systemImage: "arrow.clockwise") }
                            }
                            Button { phone.remove(job.id); dismiss() } label: { Label("Убрать из списка", systemImage: "xmark") }
                        }
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                    .scrollClipDisabled()

                    VStack(spacing: 0) {
                        ForEach(Array(job.tracks.enumerated()), id: \.element.id) { i, track in
                            if i > 0 { Divider().overlay(Palette.hairline).padding(.leading, 66) }
                            PhoneTrackRow(track: track)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let idx = offline.firstIndex(where: { $0.id == track.id }) {
                                        player.play(offline, startAt: idx)
                                        player.showFullPlayer = true
                                    }
                                }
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
        .onChange(of: job == nil) { _, gone in if gone { dismiss() } }
    }
}

struct PhoneTrackRow: View {
    let track: PhoneTrack
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    var body: some View {
        let offline = library.track(track.id)
        HStack(spacing: 12) {
            Artwork(image: offline.flatMap { library.artwork(for: $0) }, remote: track.item.thumb, size: 44, radius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.item.title.isEmpty ? "Трек" : track.item.title)
                    .font(.body.weight(player.current?.id == track.id ? .bold : .regular))
                    .lineLimit(1)
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(track.status == .failed ? Palette.warning : .secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            Text(Format.duration(track.item.duration)).font(.footnote.monospacedDigit()).foregroundStyle(.tertiary)
            Group {
                switch track.status {
                case .downloading: ProgressRing(progress: track.progress, size: 22)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.success)
                case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.warning)
                default: Color.clear
                }
            }
            .frame(width: 24)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var status: String {
        switch track.status {
        case .queued: return track.item.artist.isEmpty ? "В очереди" : track.item.artist
        case .downloading: return "Скачиваю \(Int(track.progress * 100))%"
        case .done:
            let who = track.item.artist.isEmpty ? "На iPhone" : track.item.artist
            return track.item.origin.map { "\(who) · с \($0)" } ?? who
        case .failed: return track.error ?? "Не получилось"
        case .cancelled: return "Остановлено"
        }
    }
}
