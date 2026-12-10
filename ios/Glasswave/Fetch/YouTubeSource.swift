import Foundation
import YouTubeKit

enum YouTubeSource {
    private static let webClient: [String: Any] = [
        "clientName": "WEB", "clientVersion": "2.20251201.01.00", "hl": "ru", "gl": "US",
    ]
    private static let musicClient: [String: Any] = [
        "clientName": "WEB_REMIX", "clientVersion": "1.20251201.01.00", "hl": "ru", "gl": "US",
    ]

    // MARK: Links

    static func videoID(from url: URL) -> String? {
        let host = (url.host() ?? "").lowercased()
        let parts = url.pathComponents.filter { $0 != "/" }
        if host == "youtu.be" { return parts.first }
        if let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value {
            return v
        }
        if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) { return parts[1] }
        return nil
    }

    static func playlistID(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "list" })?.value
    }

    static func resolve(_ url: URL) async throws -> ResolvedCollection {
        let isPlaylistPage = url.path.hasPrefix("/playlist") || videoID(from: url) == nil
        if isPlaylistPage, let list = playlistID(from: url) {
            return try await playlist(list)
        }
        guard let id = videoID(from: url) else {
            throw FetchError.message("Не понял ссылку YouTube. Откройте песню или плейлист и поделитесь ещё раз.")
        }
        let meta = await oEmbed(id)
        let item = ResolvedItem(title: meta?.title ?? "", artist: meta?.artist ?? "", duration: nil,
                                thumb: thumbnail(id), source: .youtube(id))
        return ResolvedCollection(title: item.title.isEmpty ? "YouTube" : item.title, artist: item.artist,
                                  thumb: item.thumb, isPlaylist: false, items: [item])
    }

    static func thumbnail(_ id: String) -> String { "https://i.ytimg.com/vi/\(id)/hqdefault.jpg" }

    // MARK: Metadata

    struct Meta { let title: String; let artist: String }

    static func oEmbed(_ id: String) async -> Meta? {
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(id)"),
                        URLQueryItem(name: "format", value: "json")]
        guard let url = c.url, let obj = try? await HTTP.json(url) as? [String: Any],
              let rawTitle = obj["title"] as? String else { return nil }
        let author = cleanArtist(obj["author_name"] as? String ?? "")
        return split(title: rawTitle, author: author)
    }

    /// "Artist - Song (Official Video)" → (Song, Artist); otherwise keeps the channel as artist.
    static func split(title raw: String, author: String) -> Meta {
        var title = raw
        for junk in ["(Official Video)", "(Official Music Video)", "(Official Audio)", "[Official Video]",
                     "(Lyric Video)", "(Lyrics)", "[Official Audio]", "(Audio)", "(Official Visualizer)", "(Visualizer)"] {
            title = title.replacingOccurrences(of: junk, with: "", options: .caseInsensitive)
        }
        title = title.trimmingCharacters(in: .whitespaces)
        for sep in [" - ", " – ", " — "] {
            if let r = title.range(of: sep) {
                let a = String(title[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                let t = String(title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !a.isEmpty && !t.isEmpty { return Meta(title: t, artist: a) }
            }
        }
        return Meta(title: title, artist: author)
    }

    static func cleanArtist(_ s: String) -> String {
        s.replacingOccurrences(of: " - Topic", with: "").replacingOccurrences(of: "VEVO", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: Playlists (InnerTube browse)

    static func playlist(_ listID: String) async throws -> ResolvedCollection {
        let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false")!
        let headers = ["Origin": "https://www.youtube.com", "Referer": "https://www.youtube.com/"]
        var response = try await HTTP.postJSON(endpoint, body: ["context": ["client": webClient], "browseId": "VL\(listID)"],
                                               headers: headers)
        let header = JSONWalk.first("playlistMetadataRenderer", in: response) as? [String: Any]
        let title = (header?["title"] as? String) ?? JSONWalk.text(JSONWalk.first("pageHeaderRenderer", in: response)
            .flatMap { ($0 as? [String: Any])?["pageTitle"] }) ?? "Плейлист YouTube"

        var items: [ResolvedItem] = []
        var seen = Set<String>()
        for page in 0..<20 {
            for case let r as [String: Any] in JSONWalk.all("playlistVideoRenderer", in: response) {
                guard let id = r["videoId"] as? String, seen.insert(id).inserted else { continue }
                let raw = JSONWalk.text(r["title"]) ?? ""
                let author = cleanArtist(JSONWalk.text(r["shortBylineText"]) ?? "")
                let meta = split(title: raw, author: author)
                let dur = (r["lengthSeconds"] as? String).flatMap(Double.init)
                items.append(ResolvedItem(title: meta.title, artist: meta.artist, duration: dur,
                                          thumb: thumbnail(id), source: .youtube(id)))
            }
            guard page < 19,
                  let cont = JSONWalk.all("continuationCommand", in: response).last as? [String: Any],
                  let token = cont["token"] as? String else { break }
            let before = items.count
            response = try await HTTP.postJSON(endpoint, body: ["context": ["client": webClient], "continuation": token],
                                               headers: headers)
            if items.count == before && JSONWalk.all("playlistVideoRenderer", in: response).isEmpty { break }
        }
        if items.isEmpty {
            throw FetchError.message("Плейлист пуст или закрыт. Сделайте его открытым или доступным по ссылке.")
        }
        return ResolvedCollection(title: title, artist: "YouTube · \(items.count) треков", thumb: items.first?.thumb,
                                  isPlaylist: true, items: items)
    }

    // MARK: Search (for Spotify matches)

    /// Best video id for a song: YouTube Music "Songs" first, regular YouTube as fallback.
    static func search(_ query: String, duration: Double?) async throws -> String? {
        try await candidates(query, duration: duration).first
    }

    struct Candidate { let id: String; let title: String; let channel: String; let dur: Double?; let music: Bool }

    /// Video ids that likely are this song, best first. YouTube Music "songs" are the official audio
    /// (what Spotify plays); regular videos only fill in when those don't match.
    static func candidates(_ query: String, duration: Double?, title: String? = nil, artist: String? = nil) async throws -> [String] {
        async let music = (try? await musicSearch(query)) ?? []
        async let web = (try? await webSearch(query)) ?? []
        var all: [Candidate] = []
        for c in await music + web where !all.contains(where: { $0.id == c.id }) { all.append(c) }
        let ranked = all.map { ($0, score($0, duration: duration, title: title, artist: artist)) }.sorted { $0.1 > $1.1 }
        let good = ranked.filter { $0.1 > -60 }
        return (good.isEmpty ? Array(ranked.prefix(3)) : Array(good.prefix(6))).map { $0.0.id }
    }

    private static let unwanted = ["live", "cover", "karaoke", "instrumental", "remix", "sped up", "speed up", "slowed",
                                   "nightcore", "8d", "reverb", "bass boosted", "acoustic", "piano version", "лайв", "кавер",
                                   "минус", "ремикс"]

    private static func norm(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Same rules as the computer's server: duration first, then official audio, then the title.
    static func score(_ c: Candidate, duration: Double?, title: String?, artist: String?) -> Double {
        var s = 0.0
        if let target = duration, target > 0 {
            if let d = c.dur {
                let diff = abs(d - target)
                s += diff <= 2 ? 50 : diff <= 5 ? 35 : diff <= 10 ? 15 : diff <= 30 ? -10 : -50
            } else { s -= 5 }
        }
        if c.music { s += 15 }
        let name = " " + norm(c.title) + " "
        let wanted = " " + norm(title ?? "") + " "
        for word in unwanted where name.contains(" \(word) ") && !wanted.contains(" \(word) ") { s -= 40 }
        if let title, !title.isEmpty {
            let t = norm(title.components(separatedBy: " (")[0].components(separatedBy: " - ")[0])
            if !t.isEmpty && name.contains(t) { s += 20 }
        }
        let channel = norm(c.channel)
        if c.channel.hasSuffix(" - Topic") { s += 10 }
        if let artist, let first = artist.components(separatedBy: ",").first.map(norm), !first.isEmpty,
           channel.contains(first) || name.contains(first) { s += 10 }
        return s
    }

    private static func musicSearch(_ query: String) async throws -> [Candidate] {
        let url = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")!
        let resp = try await HTTP.postJSON(url, body: [
            "context": ["client": musicClient],
            "query": query,
            "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D",   // "Songs" filter
        ], headers: ["Origin": "https://music.youtube.com", "Referer": "https://music.youtube.com/"])
        var out: [Candidate] = []
        for case let r as [String: Any] in JSONWalk.all("musicResponsiveListItemRenderer", in: resp) {
            guard let id = JSONWalk.first("videoId", in: r) as? String, !out.contains(where: { $0.id == id }) else { continue }
            let texts = JSONWalk.all("text", in: r["flexColumns"] ?? []).compactMap { $0 as? String }
            let dur = texts.lazy.compactMap { JSONWalk.seconds(fromClock: $0) }.first
            // first column: title; then "artist • album • 3:33"
            out.append(Candidate(id: id, title: texts.first ?? "", channel: texts.dropFirst().joined(separator: " "),
                                 dur: dur, music: true))
            if out.count >= 8 { break }
        }
        return out
    }

    private static func webSearch(_ query: String) async throws -> [Candidate] {
        let url = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false")!
        let resp = try await HTTP.postJSON(url, body: [
            "context": ["client": webClient], "query": query, "params": "EgIQAQ%3D%3D",  // videos only
        ], headers: ["Origin": "https://www.youtube.com", "Referer": "https://www.youtube.com/"])
        var out: [Candidate] = []
        for case let r as [String: Any] in JSONWalk.all("videoRenderer", in: resp) {
            guard let id = r["videoId"] as? String else { continue }
            let dur = JSONWalk.text(r["lengthText"]).flatMap(JSONWalk.seconds(fromClock:))
            out.append(Candidate(id: id, title: JSONWalk.text(r["title"]) ?? "",
                                 channel: JSONWalk.text(r["ownerText"]) ?? "", dur: dur, music: false))
            if out.count >= 8 { break }
        }
        return out
    }

    // MARK: Audio stream

    static func audio(videoID: String, item: ResolvedItem, keepMetadata: Bool = false) async throws -> (AudioFile, ResolvedItem) {
        var video = YouTube(videoID: videoID, methods: [.local])
        var streams = (try? await video.streams) ?? []
        // Local extraction sometimes returns nothing usable without failing: ask the remote extractor then.
        if usable(streams) == nil {
            let remote = YouTube(videoID: videoID, methods: [.remote])
            if let more = try? await remote.streams, usable(more) != nil {
                streams = more
                video = remote
            }
        }
        guard let picked = usable(streams) else {
            throw FetchError.message("YouTube не отдал это видео: оно недоступно, с ограничением по возрасту или YouTube что-то поменял.")
        }
        let (stream, isVideo) = picked
        try await stream.waitUntilAvailable()

        var refined = item
        if !keepMetadata, refined.title.isEmpty, let meta = await oEmbed(videoID) {
            refined.title = meta.title
            refined.artist = meta.artist
        }
        if refined.title.isEmpty, let m = try? await video.metadata { refined.title = m.title }
        if refined.thumb == nil { refined.thumb = thumbnail(videoID) }

        let query = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let clen = query.first(where: { $0.name == "clen" })?.value.flatMap(Int.init)
        // YouTube's own duration (AVFoundation misreads it for DASH audio files)
        if let dur = query.first(where: { $0.name == "dur" })?.value.flatMap(Double.init), dur > 0 {
            refined.duration = dur
        }
        if isVideo {
            return (AudioFile(url: stream.url, ext: "mp4", expectedLength: clen, extractAudio: true), refined)
        }
        let ext = stream.fileExtension == .m4a ? "m4a" : stream.fileExtension.rawValue
        var file = AudioFile(url: stream.url, ext: ext, expectedLength: clen)
        file.remux = ext == "m4a"
        file.duration = refined.duration
        return (file, refined)
    }

    /// Best audio-only AAC stream; failing that, the smallest video with sound (its audio is extracted later).
    static func usable(_ streams: [YouTubeKit.Stream]) -> (YouTubeKit.Stream, Bool)? {
        let audio = streams.filterAudioOnly()
        if let s = audio.filter({ $0.fileExtension == .m4a }).highestAudioBitrateStream()
            ?? audio.filter({ $0.isNativelyPlayable }).highestAudioBitrateStream() {
            return (s, false)
        }
        if let s = streams.filterVideoAndAudio().filter({ $0.isNativelyPlayable && $0.fileExtension == .mp4 })
            .lowestResolutionStream() {
            return (s, true)
        }
        return nil
    }
}
