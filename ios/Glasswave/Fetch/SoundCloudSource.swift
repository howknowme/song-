import Foundation

enum SoundCloudSource {
    private actor ClientIDCache {
        var value: String?
        func get() -> String? { value }
        func set(_ v: String?) { value = v }
    }
    private static let cache = ClientIDCache()

    /// SoundCloud's public web client id, read from its own scripts (same approach as yt-dlp).
    static func clientID(refresh: Bool = false) async throws -> String {
        if !refresh, let id = await cache.get() { return id }
        let html = try await HTTP.text(URL(string: "https://soundcloud.com/")!,
                                       headers: ["User-Agent": HTTP.desktopUserAgent])
        if let id = matches(#""(?:clientId|client_id)"\s*:\s*"([0-9a-zA-Z]{32})""#, in: html).first {
            await cache.set(id)
            return id
        }
        let scripts = matches(#"<script[^>]+src="(https://a-v2\.sndcdn\.com/assets/[^"]+\.js)""#, in: html)
            + matches(#"src="(https://m\.sndcdn\.com/_next/static/[^"]+\.js)""#, in: html)
        for src in scripts.reversed() {
            guard let url = URL(string: src), let js = try? await HTTP.text(url) else { continue }
            if let id = matches(#"client_id\s*[:=]\s*"([0-9a-zA-Z]{32})""#, in: js).first {
                await cache.set(id)
                return id
            }
        }
        throw FetchError.message("SoundCloud не пускает. Попробуйте позже.")
    }

    private static func api(_ path: String, _ query: [String: String] = [:]) async throws -> Any {
        for attempt in 0..<2 {
            let id = try await clientID(refresh: attempt == 1)
            var c = URLComponents(string: "https://api-v2.soundcloud.com\(path)")!
            c.queryItems = (query.merging(["client_id": id]) { a, _ in a }).map { URLQueryItem(name: $0, value: $1) }
            do {
                return try await HTTP.json(c.url!)
            } catch let _ where attempt == 0 {
                continue  // client id may have rotated
            }
        }
        throw FetchError.message("SoundCloud не ответил.")
    }

    static func resolve(_ url: URL) async throws -> ResolvedCollection {
        // short links (on.soundcloud.com/…) redirect to the real page
        var page = url
        if url.host()?.hasPrefix("on.") == true || url.host() == "snd.sc" {
            page = try await HTTP.data(url).1
        }
        guard let obj = try await api("/resolve", ["url": page.absoluteString]) as? [String: Any] else {
            throw FetchError.message("SoundCloud не нашёл эту ссылку.")
        }
        let kind = obj["kind"] as? String ?? ""
        if kind == "track" {
            let item = makeItem(obj)
            return ResolvedCollection(title: item.title, artist: item.artist, thumb: item.thumb, isPlaylist: false, items: [item])
        }
        guard kind == "playlist" || kind == "system-playlist", let tracks = obj["tracks"] as? [[String: Any]] else {
            throw FetchError.message("Это не трек и не плейлист SoundCloud.")
        }
        // SoundCloud returns only ids for most tracks of long playlists — fetch the rest in batches
        var full: [Int: [String: Any]] = [:]
        for t in tracks where t["title"] != nil { if let id = t["id"] as? Int { full[id] = t } }
        let missing = tracks.compactMap { $0["id"] as? Int }.filter { full[$0] == nil }
        for start in stride(from: 0, to: missing.count, by: 50) {
            let ids = missing[start..<min(start + 50, missing.count)].map(String.init).joined(separator: ",")
            if let batch = try? await api("/tracks", ["ids": ids]) as? [[String: Any]] {
                for t in batch { if let id = t["id"] as? Int { full[id] = t } }
            }
        }
        let items = tracks.compactMap { $0["id"] as? Int }.compactMap { full[$0] }.map(makeItem)
        let user = (obj["user"] as? [String: Any])?["username"] as? String ?? ""
        return ResolvedCollection(title: obj["title"] as? String ?? "Плейлист SoundCloud", artist: user,
                                  thumb: artwork(obj) ?? items.first?.thumb, isPlaylist: true, items: items)
    }

    /// CI diagnostics: the first search results with the fields the match looks at.
    static func debugSearch(_ q: String) async throws -> String {
        let obj = try await api("/search/tracks", ["q": q, "limit": "5"])
        guard let tracks = (obj as? [String: Any])?["collection"] as? [[String: Any]] else {
            return "no collection: \(String(describing: obj).prefix(300))"
        }
        return tracks.map { t in
            let user = (t["user"] as? [String: Any])?["username"] ?? "-"
            let pub = (t["publisher_metadata"] as? [String: Any])?["artist"] ?? "-"
            return "\(t["id"] ?? "-") '\(t["title"] ?? "-")' user=\(user) pub=\(pub) dur=\(t["duration"] ?? "-") full=\(t["full_duration"] ?? "-") policy=\(t["policy"] ?? "-") streamable=\(t["streamable"] ?? "-")"
        }.joined(separator: " | ")
    }

    /// Finds this Spotify song on SoundCloud: only full tracks (no Go+ previews) uploaded under the artist's name.
    static func match(title: String, artist: String, duration: Double?) async -> Int? {
        let first = artist.components(separatedBy: ",").first ?? artist
        guard let obj = try? await api("/search/tracks", ["q": "\(first) \(title)", "limit": "10"]) as? [String: Any],
              let tracks = obj["collection"] as? [[String: Any]] else { return nil }
        for t in tracks {
            guard ["ALLOW", "MONETIZE"].contains(t["policy"] as? String ?? ""), (t["streamable"] as? Bool) != false,
                  let id = t["id"] as? Int else { continue }
            let full = (t["full_duration"] as? Double) ?? (t["duration"] as? Double)
            if let d = t["duration"] as? Double, let full, abs(d - full) > 1000 { continue }  // a snippet
            let publisher = t["publisher_metadata"] as? [String: Any]
            let user = (t["user"] as? [String: Any])?["username"] as? String ?? ""
            let names = [publisher?["artist"] as? String, user].compactMap { $0 }.filter { !$0.isEmpty }
            for name in names where SongMatch.isSame(title: title, artist: artist, duration: duration,
                                                     candTitle: t["title"] as? String ?? "", candArtist: name,
                                                     candDuration: (t["duration"] as? Double).map { $0 / 1000 }) {
                return id
            }
        }
        return nil
    }

    private static func makeItem(_ t: [String: Any]) -> ResolvedItem {
        let publisher = t["publisher_metadata"] as? [String: Any]
        let user = (t["user"] as? [String: Any])?["username"] as? String ?? ""
        let artist = (publisher?["artist"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? user
        return ResolvedItem(title: t["title"] as? String ?? "Трек", artist: artist,
                            duration: (t["duration"] as? Double).map { $0 / 1000 },
                            thumb: artwork(t), album: publisher?["album_title"] as? String,
                            source: .soundcloud(t["id"] as? Int ?? 0))
    }

    private static func artwork(_ obj: [String: Any]) -> String? {
        let raw = (obj["artwork_url"] as? String) ?? ((obj["user"] as? [String: Any])?["avatar_url"] as? String)
        return raw?.replacingOccurrences(of: "-large.", with: "-t500x500.")
    }

    static func audio(trackID: Int, item: ResolvedItem) async throws -> (AudioFile, ResolvedItem) {
        guard let tracks = try await api("/tracks", ["ids": String(trackID)]) as? [[String: Any]],
              let track = tracks.first,
              let media = track["media"] as? [String: Any],
              let transcodings = media["transcodings"] as? [[String: Any]] else {
            throw FetchError.message("SoundCloud не отдал этот трек.")
        }
        if (track["policy"] as? String) == "SNIP" {
            throw FetchError.message("Этот трек на SoundCloud доступен только по подписке Go+.")
        }
        func proto(_ t: [String: Any]) -> String { (t["format"] as? [String: Any])?["protocol"] as? String ?? "" }
        func mime(_ t: [String: Any]) -> String { (t["format"] as? [String: Any])?["mime_type"] as? String ?? "" }
        // progressive MP3 first, then plain (unencrypted) HLS
        let ordered = transcodings.filter { proto($0) == "progressive" }
            + transcodings.filter { proto($0) == "hls" && mime($0).contains("mpeg") }
            + transcodings.filter { proto($0) == "hls" && mime($0).contains("mp4") }
        for t in ordered {
            guard let link = t["url"] as? String, var c = URLComponents(string: link) else { continue }
            var q = c.queryItems ?? []
            if let auth = track["track_authorization"] as? String { q.append(URLQueryItem(name: "track_authorization", value: auth)) }
            q.append(URLQueryItem(name: "client_id", value: try await clientID()))
            c.queryItems = q
            guard let url = c.url, let obj = try? await HTTP.json(url) as? [String: Any],
                  let streamString = obj["url"] as? String, let stream = URL(string: streamString) else { continue }
            let isHLS = proto(t) == "hls"
            let ext = mime(t).contains("mpeg") ? "mp3" : "m4a"
            return (AudioFile(url: stream, ext: ext, hlsPlaylist: isHLS), makeItem(track))
        }
        throw FetchError.message("SoundCloud защищает этот трек — скачать его нельзя.")
    }

    static func matches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            $0.numberOfRanges > 1 ? ns.substring(with: $0.range(at: 1)) : nil
        }
    }
}
