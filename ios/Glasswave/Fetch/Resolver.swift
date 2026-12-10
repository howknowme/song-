import Foundation

// On-device downloading: turns a link into a list of songs, then each song into an audio file URL.
// Supported on the phone itself: YouTube, YouTube Music, SoundCloud, Spotify (matched on YouTube Music).

struct ResolvedItem: Codable, Hashable, Sendable {
    enum Source: Codable, Hashable, Sendable {
        case youtube(String)        // video id
        case soundcloud(Int)        // track id
        case search(String)         // "artist title", found on YouTube Music at download time
    }

    var title: String
    var artist: String
    var duration: Double?
    var thumb: String?
    var album: String?
    var source: Source
    /// Where a Spotify song was actually downloaded from (Bandcamp, SoundCloud, YouTube Music).
    var origin: String? = nil
}

struct ResolvedCollection: Sendable {
    var title: String
    var artist: String
    var thumb: String?
    var isPlaylist: Bool
    var items: [ResolvedItem]
}

struct AudioFile: Sendable {
    let url: URL
    let ext: String
    var headers: [String: String] = [:]
    var hlsPlaylist = false
    var expectedLength: Int?
    /// The file is a video (mp4): keep only its sound after downloading.
    var extractAudio = false
    /// YouTube DASH m4a: rewrite into a plain m4a so players see the real length.
    var remux = false
    /// The real length in seconds, when known (used to trim a remuxed file).
    var duration: Double?
    /// Tags to write into the file (Spotify songs keep Spotify's names and cover).
    var tags: FileTags?
}

struct FileTags: Sendable {
    var title: String
    var artist: String
    var album: String?
    var artwork: URL?
}

enum FetchError: LocalizedError {
    case unsupported
    case message(String)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "Этот сайт iPhone сам не скачивает. Подойдут YouTube, YouTube Music, SoundCloud и Spotify — или подключите компьютер."
        case .message(let m): return m
        }
    }
}

enum Resolver {
    enum Site { case youtube, soundcloud, spotify }

    static func site(of url: URL) -> Site? {
        let host = (url.host() ?? "").lowercased()
        if host == "youtu.be" || host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") { return .youtube }
        if host.hasSuffix("soundcloud.com") || host == "snd.sc" || host == "on.soundcloud.com" { return .soundcloud }
        if host.hasSuffix("spotify.com") || host == "spotify.link" { return .spotify }
        return nil
    }

    static func canHandle(_ link: String) -> Bool {
        URL(string: link).flatMap(site(of:)) != nil
    }

    static func resolve(_ link: String) async throws -> ResolvedCollection {
        guard let url = URL(string: link), let site = site(of: url) else { throw FetchError.unsupported }
        switch site {
        case .youtube: return try await YouTubeSource.resolve(url)
        case .soundcloud: return try await SoundCloudSource.resolve(url)
        case .spotify: return try await SpotifySource.resolve(url)
        }
    }

    /// Finds the audio for one song. Returns the file location and the item with refined metadata.
    static func audio(for item: ResolvedItem) async throws -> (AudioFile, ResolvedItem) {
        switch item.source {
        case .youtube(let id):
            return try await YouTubeSource.audio(videoID: id, item: item)
        case .soundcloud(let id):
            return try await SoundCloudSource.audio(trackID: id, item: item)
        case .search(let query):
            let tags = FileTags(title: item.title, artist: item.artist, album: item.album,
                                artwork: item.thumb.flatMap(URL.init(string:)))
            // 1. Bandcamp: the artist's own upload
            if let bc = await BandcampSource.match(title: item.title, artist: item.artist, duration: item.duration),
               let stream = bc.stream {
                var file = AudioFile(url: stream, ext: "mp3")
                file.tags = tags
                var refined = item
                refined.origin = "Bandcamp"
                return (file, refined)
            }
            // 2. SoundCloud: a full track under the artist's name
            if let id = await SoundCloudSource.match(title: item.title, artist: item.artist, duration: item.duration),
               let found = try? await SoundCloudSource.audio(trackID: id, item: item) {
                var tagged = found.0
                tagged.tags = tags
                var refined = item
                refined.source = .soundcloud(id)
                refined.origin = "SoundCloud"
                return (tagged, refined)
            }
            // 3. YouTube Music: the official audio with the same length
            let hits = try await YouTubeSource.candidates(query, duration: item.duration, title: item.title, artist: item.artist)
            guard !hits.isEmpty else { throw FetchError.message("Не нашёл эту песню на YouTube Music.") }
            var lastError: Error?
            for hit in hits.prefix(4) {
                var refined = item
                refined.source = .youtube(hit)
                do {
                    var (file, _) = try await YouTubeSource.audio(videoID: hit, item: refined, keepMetadata: true)
                    file.tags = tags
                    refined.origin = "YouTube Music"
                    return (file, refined)  // keep Spotify's names and duration
                } catch {
                    lastError = error
                }
            }
            throw lastError ?? FetchError.message("Не нашёл эту песню на YouTube Music.")
        }
    }
}

// MARK: - Small HTTP + JSON helpers

enum HTTP {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    /// Some sites (SoundCloud) serve a stripped-down page to phones.
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept-Language": "ru,en;q=0.8"]
        return URLSession(configuration: c)
    }()

    static func data(_ url: URL, headers: [String: String] = [:]) async throws -> (Data, URL) {
        var req = URLRequest(url: url)
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw FetchError.message(http.statusCode == 404 ? "Ничего не найдено по этой ссылке." : "Сайт ответил ошибкой \(http.statusCode).")
        }
        return (data, http.url ?? url)
    }

    static func text(_ url: URL, headers: [String: String] = [:]) async throws -> String {
        String(decoding: try await data(url, headers: headers).0, as: UTF8.self)
    }

    static func json(_ url: URL, headers: [String: String] = [:]) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await data(url, headers: headers).0)
    }

    static func postJSON(_ url: URL, body: [String: Any], headers: [String: String] = [:]) async throws -> Any {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw FetchError.message("Сайт не ответил на запрос.")
        }
        return try JSONSerialization.jsonObject(with: data)
    }
}

enum JSONWalk {
    /// All values stored under `key`, anywhere in the tree, in document order.
    static func all(_ key: String, in node: Any) -> [Any] {
        var out: [Any] = []
        collect(key, node, &out)
        return out
    }

    static func first(_ key: String, in node: Any) -> Any? {
        all(key, in: node).first
    }

    private static func collect(_ key: String, _ node: Any, _ out: inout [Any]) {
        if let dict = node as? [String: Any] {
            for (k, v) in dict.sorted(by: { $0.key < $1.key }) {
                if k == key { out.append(v) }
                collect(key, v, &out)
            }
        } else if let arr = node as? [Any] {
            for v in arr { collect(key, v, &out) }
        }
    }

    /// Text of a YouTube "runs"/"simpleText" object.
    static func text(_ node: Any?) -> String? {
        guard let dict = node as? [String: Any] else { return node as? String }
        if let s = dict["simpleText"] as? String { return s }
        if let runs = dict["runs"] as? [[String: Any]] {
            let t = runs.compactMap { $0["text"] as? String }.joined()
            return t.isEmpty ? nil : t
        }
        if let s = dict["content"] as? String { return s }
        return nil
    }

    static func seconds(fromClock s: String) -> Double? {
        let parts = s.split(separator: ":").compactMap { Double($0) }
        guard (2...3).contains(parts.count), parts.count == s.split(separator: ":").count else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}
