import Foundation

/// Strict "is this the same song as on Spotify" check for Bandcamp and SoundCloud results.
/// (YouTube Music results are ranked instead, see YouTubeSource.score.)
enum SongMatch {
    static let unwanted = ["live", "cover", "karaoke", "instrumental", "remix", "sped up", "speed up", "slowed",
                           "nightcore", "8d", "reverb", "bass boosted", "acoustic", "piano version", "edit", "extended",
                           "лайв", "кавер", "минус", "ремикс"]

    static func norm(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// "Song (feat. X) - 2011 Remaster" → "song"
    static func core(_ title: String) -> String {
        var t = title
        for sep in [" (", " [", " - ", " – ", " feat.", " ft."] {
            if let r = t.range(of: sep, options: .caseInsensitive), r.lowerBound > t.startIndex { t = String(t[..<r.lowerBound]) }
        }
        return norm(t)
    }

    static func artists(_ s: String) -> [String] {
        s.components(separatedBy: CharacterSet(charactersIn: ",&")).map(norm).filter { !$0.isEmpty }
    }

    /// - Parameters: `title`/`artist`/`duration` come from Spotify; `candTitle`/`candArtist`/`candDuration` from the site.
    static func isSame(title: String, artist: String, duration: Double?,
                       candTitle: String, candArtist: String, candDuration: Double?) -> Bool {
        guard let duration, duration > 0, let candDuration, abs(candDuration - duration) <= 3 else { return false }
        let wantArtists = artists(artist)
        let have = norm(candArtist)
        guard !have.isEmpty, wantArtists.contains(where: { have.contains($0) || $0.contains(have) }) else { return false }

        // SoundCloud titles often repeat the artist: "Artist - Song"
        var name = candTitle
        if let r = name.range(of: " - "), wantArtists.contains(where: { norm(String(name[..<r.lowerBound])).contains($0) }) {
            name = String(name[r.upperBound...])
        }
        let want = core(title)
        guard !want.isEmpty, core(name) == want || norm(name).hasPrefix(want + " ") || norm(name) == want else { return false }
        let padded = " " + norm(name) + " ", wanted = " " + norm(title) + " "
        return !unwanted.contains { padded.contains(" \($0) ") && !wanted.contains(" \($0) ") }
    }
}
