import SwiftUI

/// Compact player that floats above the tab bar.
struct MiniPlayer: View {
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    var body: some View {
        if let track = player.current {
            HStack(spacing: 12) {
                Artwork(image: library.artwork(for: track), size: 40, radius: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if !track.artist.isEmpty {
                        Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(player.isPlaying ? "Пауза" : "Играть")
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .frame(width: 36, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Следующий трек")
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .padding(.vertical, 7)
            .overlay(alignment: .bottom) {
                GeometryReader { geo in
                    Capsule()
                        .fill(.white.opacity(0.7))
                        .frame(width: geo.size.width * (player.duration > 0 ? min(1, player.time / player.duration) : 0), height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 18)
                .padding(.bottom, 2)
            }
            .glass(cornerRadius: 20, interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: 20))
            .onTapGesture { player.showFullPlayer = true }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// Full-screen player.
struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var scrubbing = false
    @State private var scrubTime: Double = 0
    @State private var pendingSeek: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width - 56, 360)
            VStack(spacing: 0) {
                Capsule().fill(.white.opacity(0.3)).frame(width: 38, height: 5).padding(.top, 10)

                Spacer(minLength: 20)

                if let track = player.current {
                    Artwork(image: library.artwork(for: track), size: side, radius: 22)
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
                        .scaleEffect(player.isPlaying ? 1 : 0.9)
                        .animation(.spring(response: 0.5, dampingFraction: 0.75), value: player.isPlaying)

                    Spacer(minLength: 28)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.title2.weight(.bold)).lineLimit(2)
                        Text(track.artist.isEmpty ? " " : track.artist).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)

                    scrubber.padding(.horizontal, 28).padding(.top, 22)

                    controls.padding(.top, 18)

                    HStack {
                        Button { player.repeatAll.toggle() } label: {
                            Image(systemName: "repeat")
                                .foregroundStyle(player.repeatAll ? Palette.ink : .white.opacity(0.35))
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(player.repeatAll ? "Повтор включён" : "Повтор выключен")
                        Spacer()
                        Text("Трек \(player.index + 1) из \(player.queue.count)")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Color.clear.frame(width: 44, height: 44)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 10)
                } else {
                    EmptyState(symbol: "music.note", title: "Ничего не играет", message: "Выберите песню в медиатеке.")
                }

                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .buttonStyle(.plain)
        .onChange(of: player.current == nil) { _, isEmpty in if isEmpty { dismiss() } }
    }

    private var scrubber: some View {
        let shown = scrubbing ? scrubTime : player.time
        let total = max(player.duration, 1)
        return VStack(spacing: 6) {
            // Seeks when the drag ends, and also shortly after the last change: on some iOS versions the
            // slider doesn't report the end of a drag (or a tap on the track) at all.
            Slider(value: Binding(get: { shown }, set: { value in
                scrubTime = value
                scrubbing = true
                pendingSeek?.cancel()
                pendingSeek = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    player.seek(to: value)
                    scrubbing = false
                }
            }), in: 0...total) { editing in
                if !editing, scrubbing {
                    pendingSeek?.cancel()
                    player.seek(to: scrubTime)
                    scrubbing = false
                }
            }
            .tint(Palette.ink)
            HStack {
                Text(Format.duration(shown).isEmpty ? "0:00" : Format.duration(shown))
                Spacer()
                Text("-" + (Format.duration(max(0, total - shown)).isEmpty ? "0:00" : Format.duration(max(0, total - shown))))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 34) {
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 28)).frame(width: 64, height: 64)
            }
            .accessibilityLabel("Предыдущий трек")
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 34))
                    .frame(width: 84, height: 84)
                    .glass(cornerRadius: 42, interactive: true)
            }
            .accessibilityLabel(player.isPlaying ? "Пауза" : "Играть")
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 28)).frame(width: 64, height: 64)
            }
            .accessibilityLabel("Следующий трек")
        }
    }
}
