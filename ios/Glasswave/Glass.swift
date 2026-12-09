import SwiftUI

// Restrained palette: graphite and frosted glass. The only color comes from album art.
enum Palette {
    static let base = Color(red: 0.075, green: 0.078, blue: 0.086)     // #131416
    static let baseLow = Color(red: 0.035, green: 0.037, blue: 0.042)  // #090A0B
    static let ink = Color(white: 0.96)
    static let hairline = Color.white.opacity(0.10)
    static let success = Color(red: 0.62, green: 0.82, blue: 0.72)     // muted sage
    static let warning = Color(red: 0.95, green: 0.74, blue: 0.48)     // muted amber
}

extension View {
    /// Liquid Glass on iOS 26, frosted material on older systems.
    @ViewBuilder
    func glass(cornerRadius: CGFloat = 22, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular,
                             in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04), .white.opacity(0.10)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 0.7)
                )
        }
    }

    /// Common screen chrome: graphite backdrop tinted by the current cover, mini player above the tab bar.
    func screen() -> some View {
        modifier(ScreenChrome())
    }
}

private struct ScreenChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayer() }
    }
}

struct Backdrop: View {
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    var body: some View {
        ZStack {
            LinearGradient(colors: [Palette.base, Palette.baseLow], startPoint: .top, endPoint: .bottom)
            if let track = player.current, let image = library.artwork(for: track) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 90)
                    .saturation(0.55)
                    .opacity(0.30)
                    .transition(.opacity)
                    .id(track.id)
            }
            // a single soft light from above, like light on brushed metal
            RadialGradient(colors: [.white.opacity(0.07), .clear], center: .top, startRadius: 0, endRadius: 520)
        }
        .animation(.easeInOut(duration: 0.8), value: player.current?.id)
        .ignoresSafeArea()
    }
}

/// Square cover: local file for offline tracks, remote URL for jobs on the computer.
struct Artwork: View {
    var image: UIImage? = nil
    var remote: String? = nil
    var size: CGFloat
    var radius: CGFloat = 10

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let remote, let url = URL(string: remote) {
                AsyncImage(url: url) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() } else { placeholder }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(0.06))
            Image(systemName: "music.note")
                .font(.system(size: size * 0.34, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
        }
    }
}

/// Thin progress ring with a stop square, like the App Store download button.
struct ProgressRing: View {
    var progress: Double
    var indeterminate = false
    var size: CGFloat = 30
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.14), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: indeterminate ? 0.25 : max(0.02, progress))
                .stroke(Palette.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .rotationEffect(.degrees(indeterminate && spin ? 360 : 0))
                .animation(.easeOut(duration: 0.4), value: progress)
        }
        .frame(width: size, height: size)
        .onAppear {
            guard indeterminate else { return }
            withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true }
        }
    }
}

struct EmptyState: View {
    var symbol: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 84, height: 84)
                .glass(cornerRadius: 42)
                .padding(.bottom, 8)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}
