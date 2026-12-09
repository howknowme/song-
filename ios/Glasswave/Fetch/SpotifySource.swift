import Foundation

/// Spotify audio is DRM-protected, so (like spotdl) we read the song list from Spotify
/// and download each song from YouTube Music.
enum SpotifySource {
    static func resolve(_ url: URL) async throws -> ResolvedCollection {
        let (kind, id) = try await normalize(url)

        let embed = URL(string: "https://open.spotify.com/embed/\(kind)/\(id)")!
        let html = try await HTTP.text(embed)
        guard let json = nextData(in: html), let entity = JSONWalk.first("entity", in: json) as? [String: Any] else {
            throw FetchError.message("Spotify не отдал список песен. Проверьте, что плейлист открытый.")
        }

        let image = bestImage(entity)
        if let list = entity["trackList"] as? [[String: Any]], !list.isEmpty {
            let items: [ResolvedItem] = list.compactMap { t in
                guard let title = t["title"] as? String else { return nil }
                let artist = cleanSubtitle(t["subtitle"] as? String ?? "")
                let dur = (t["duration"] as? Double).map { $0 / 1000 }
                return ResolvedItem(title: title, artist: artist, duration: dur, thumb: image,
                                    album: kind == "album" ? entity["name"] as? String : nil,
                                    source: .search("\(artist) \(title)"))
            }
            let name = (entity["name"] as? String) ?? (entity["title"] as? String) ?? "Spotify"
            let subtitle = cleanSubtitle(entity["subtitle"] as? String ?? "")
            return ResolvedCollection(title: name, artist: subtitle.isEmpty ? "Spotify" : subtitle,
                                      thumb: image, isPlaylist: true, items: items)
        }

        // a single track
        let title = (entity["name"] as? String) ?? (entity["title"] as? String) ?? ""
        guard !title.isEmpty else { throw FetchError.message("Не удалось прочитать песню из Spotify.") }
        let artists = (entity["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ")
            ?? cleanSubtitle(entity["subtitle"] as? String ?? "")
        let dur = (entity["duration"] as? Double).map { $0 / 1000 }
        let item = ResolvedItem(title: title, artist: artists, duration: dur, thumb: image,
                                source: .search("\(artists) \(title)"))
        return ResolvedCollection(title: title, artist: artists, thumb: image, isPlaylist: false, items: [item])
    }

    /// open.spotify.com/intl-ru/track/ID?si=… or spotify.link/… → ("track", ID)
    static func normalize(_ url: URL) async throws -> (String, String) {
        if let found = parse(url.absoluteString) { return found }
        // short link: follow it, the page or redirect contains the real address
        let (data, final) = try await HTTP.data(url)
        if let found = parse(final.absoluteString) ?? parse(String(decoding: data, as: UTF8.self)) { return found }
        throw FetchError.message("Это ссылка Spotify, но не на песню, альбом или плейлист.")
    }

    private static func parse(_ text: String) -> (String, String)? {
        let pattern = #"open\.spotify\.com/(?:intl-[a-z]{2}(?:-[A-Za-z]{2})?/)?(?:embed/)?(track|album|playlist|artist)/([A-Za-z0-9]{10,})"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let k = Range(m.range(at: 1), in: text), let i = Range(m.range(at: 2), in: text) else { return nil }
        return (String(text[k]), String(text[i]))
    }

    private static func nextData(in html: String) -> Any? {
        guard let start = html.range(of: #"<script id="__NEXT_DATA__" type="application/json">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8))
    }

    private static func bestImage(_ entity: [String: Any]) -> String? {
        var urls: [(String, Int)] = []
        for key in ["visualIdentity", "coverArt", "images"] {
            for case let img as [String: Any] in (JSONWalk.all("image", in: entity[key] ?? [:]).flatMap { ($0 as? [Any]) ?? [] }
                                                  + JSONWalk.all("sources", in: entity[key] ?? [:]).flatMap { ($0 as? [Any]) ?? [] }
                                                  + ((entity[key] as? [Any]) ?? [])) {
                if let u = img["url"] as? String {
                    let w = (img["maxWidth"] as? Int) ?? (img["width"] as? Int) ?? 0
                    urls.append((u, w))
                }
            }
        }
        return urls.max { $0.1 < $1.1 }?.0
    }

    private static func cleanSubtitle(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00a0}", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
