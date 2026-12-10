import Foundation

/// Bandcamp: artists upload their own music there, so a match is the original recording.
/// The free stream is a 128 kbps MP3 (what bandcamp.com plays without buying).
enum BandcampSource {
    struct Track: Sendable {
        let url: URL
        let title: String
        let artist: String
        let duration: Double?
        let stream: URL?
    }

    /// Finds this Spotify song on Bandcamp; nil when there's no exact match.
    static func match(title: String, artist: String, duration: Double?) async -> Track? {
        let first = artist.components(separatedBy: ",").first ?? artist
        guard let results = try? await search("\(first) \(title)") else { return nil }
        let want = SongMatch.core(title)
        // only open pages whose search heading already looks right
        let likely = results.filter { SongMatch.norm($0.title).contains(want) }.prefix(3)
        for r in likely {
            guard let t = try? await track(r.url), t.stream != nil else { continue }
            if SongMatch.isSame(title: title, artist: artist, duration: duration,
                                candTitle: t.title, candArtist: t.artist, candDuration: t.duration) {
                return t
            }
        }
        return nil
    }

    /// Track results: the site's own search-box API first, the search page as a fallback.
    static func search(_ query: String) async throws -> [(url: URL, title: String)] {
        if let found = try? await autocomplete(query), !found.isEmpty { return found }
        return try await searchPage(query)
    }

    /// The JSON API behind bandcamp.com's search box.
    static func autocomplete(_ query: String) async throws -> [(url: URL, title: String)] {
        let url = URL(string: "https://bandcamp.com/api/bcsearch_public_api/1/autocomplete_elastic")!
        let resp = try await HTTP.postJSON(url, body: ["search_text": query, "search_filter": "t",
                                                       "full_page": false, "fan_id": NSNull()],
                                           headers: ["User-Agent": HTTP.desktopUserAgent, "Origin": "https://bandcamp.com",
                                                     "Referer": "https://bandcamp.com/"])
        let results = ((resp as? [String: Any])?["auto"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
        return results.compactMap { r in
            guard (r["type"] as? String) == "t", let path = r["item_url_path"] as? String,
                  let url = URL(string: path.hasPrefix("http") ? path : (r["item_url_root"] as? String ?? "") + path) else { return nil }
            return (url: url, title: r["name"] as? String ?? "")
        }
    }

    static func searchPage(_ query: String) async throws -> [(url: URL, title: String)] {
        var c = URLComponents(string: "https://bandcamp.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "item_type", value: "t")]
        let html = try await HTTP.text(c.url!, headers: ["User-Agent": HTTP.desktopUserAgent])
        var out: [(url: URL, title: String)] = []
        for block in html.components(separatedBy: "class=\"searchresult").dropFirst() {
            let heading = SoundCloudSource.matches(#"class="heading">\s*<a[^>]*>([\s\S]*?)</a>"#, in: block).first ?? ""
            let link = SoundCloudSource.matches(#"class="itemurl">\s*<a[^>]*>([^<]+)</a>"#, in: block).first
                ?? SoundCloudSource.matches(#"class="heading">\s*<a href="([^"?]+)"#, in: block).first
            guard let link, let url = URL(string: unescape(link).trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.path.contains("/track/") else { continue }
            out.append((url: url, title: unescape(heading).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return out
    }

    /// Reads the track page's embedded data (`data-tralbum`): title, artist, length, MP3 stream.
    static func track(_ url: URL) async throws -> Track {
        let html = try await HTTP.text(url, headers: ["User-Agent": HTTP.desktopUserAgent])
        guard let raw = SoundCloudSource.matches(#"data-tralbum="([^"]+)""#, in: html).first,
              let data = unescape(raw).data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = (obj["trackinfo"] as? [[String: Any]])?.first else {
            throw FetchError.message("Bandcamp не отдал данные трека.")
        }
        let file = info["file"] as? [String: Any]
        let stream = (file?["mp3-128"] as? String).flatMap(URL.init(string:))
        let current = obj["current"] as? [String: Any]
        let title = info["title"] as? String ?? current?["title"] as? String ?? ""
        let artist = (info["artist"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? obj["artist"] as? String ?? ""
        return Track(url: url, title: title, artist: artist, duration: info["duration"] as? Double, stream: stream)
    }

    static func unescape(_ s: String) -> String {
        var t = s
        for (a, b) in [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&#x27;", "'"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t
    }
}
