import Foundation
import YouTubeKit
import AVFoundation

// Usage: FetchCheck <link> [<link> …]
// For each link: list the songs, then download the first ~512 KB of the first song's audio.
@main
struct FetchCheck {
    static func main() async {
        var failures = 0
        await diagnostics()
        for link in CommandLine.arguments.dropFirst() {
            print("\n=== \(link)")
            do {
                let c = try await Resolver.resolve(link)
                print("title: \(c.title) | artist: \(c.artist) | playlist: \(c.isPlaylist) | items: \(c.items.count)")
                for item in c.items.prefix(3) {
                    print("  - \(item.artist) — \(item.title) [\(Int(item.duration ?? 0))s] \(item.source)")
                }
                guard let first = c.items.first else { failures += 1; continue }
                let (file, refined) = try await Resolver.audio(for: first)
                print("audio: .\(file.ext) hls=\(file.hlsPlaylist) len=\(file.expectedLength ?? -1) → \(refined.artist) — \(refined.title) \(refined.source) from \(refined.origin ?? "-")")
                let started = Date()
                let (path, ext) = try await Downloader.fetch(file) { _ in }
                let size = (try? FileManager.default.attributesOfItem(atPath: path.path)[.size] as? Int) ?? 0
                let dur = try? await AVURLAsset(url: path).load(.duration).seconds
                print("downloaded: .\(ext) \(size / 1024) KB in \(Int(Date().timeIntervalSince(started)))s, playable duration \(Int(dur ?? 0))s")
                if size < 50_000 || (dur ?? 0) < 1 { failures += 1; print("TOO SMALL / NOT PLAYABLE") }
                print("OK")
            } catch {
                failures += 1
                print("FAILED: \(error.localizedDescription)")
            }
        }
        print("\nfailures: \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}

func diagnostics() async {
    print("=== diagnostics")
    // SoundCloud: does the homepage give us script bundles with a client_id?
    do {
        var req = URLRequest(url: URL(string: "https://soundcloud.com/")!)
        req.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let html = String(decoding: data, as: UTF8.self)
        let scripts = SoundCloudSource.matches(#"<script[^>]+src="(https://a-v2\.sndcdn\.com/assets/[^"]+\.js)""#, in: html)
        print("soundcloud home: HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0), \(data.count) bytes, scripts: \(scripts.count)")
        print("  sample: \(html.prefix(300).replacingOccurrences(of: "\n", with: " "))")
        let srcs = SoundCloudSource.matches(#"src="([^"]+\.js)""#, in: html)
        print("  any js: \(srcs.prefix(5))")
    } catch { print("soundcloud home failed: \(error)") }

    // Bandcamp: search → track page → strict match against its own data
    do {
        let results = try await BandcampSource.search("lofi hip hop")
        print("bandcamp search: \(results.count) tracks; first: \(results.prefix(2).map { "\($0.title) \($0.url)" })")
        if let first = results.first {
            let t = try await BandcampSource.track(first.url)
            print("bandcamp track: \(t.artist) — \(t.title) [\(t.duration ?? -1)s] stream=\(t.stream != nil)")
            let m = await BandcampSource.match(title: t.title, artist: t.artist, duration: t.duration)
            print("bandcamp self-match: \(m?.url.absoluteString ?? "none")")
        }
    } catch { print("bandcamp failed: \(error)") }
    // SoundCloud: find a known track by artist, title and length
    do {
        let raw = try await SoundCloudSource.debugSearch("Forss Flickermood")
        print("soundcloud search raw: \(raw)")
    } catch { print("soundcloud search failed: \(error)") }
    let sc = await SoundCloudSource.match(title: "Flickermood", artist: "Forss", duration: 213)
    print("soundcloud match Forss — Flickermood: \(sc.map(String.init) ?? "none") (expected 293)")

    // YouTube: what streams come back?
    for id in ["jNQXAC9IVRw", "dQw4w9WgXcQ"] {
        do {
            let streams = try await YouTube(videoID: id, methods: [.local, .remote]).streams
            let audio = streams.filterAudioOnly()
            print("yt \(id): \(streams.count) streams, audio-only \(audio.count): " +
                  audio.map { "\($0.fileExtension.rawValue) \($0.mimeType) native=\($0.isNativelyPlayable)" }.joined(separator: "; "))
        } catch { print("yt \(id) failed: \(error)") }
    }
    if let hit = try? await YouTubeSource.search("Rick Astley Never Gonna Give You Up", duration: 213) {
        let local = (try? await YouTube(videoID: hit, methods: [.local]).streams) ?? []
        let remote = (try? await YouTube(videoID: hit, methods: [.remote]).streams) ?? []
        print("search hit: \(hit) — local streams \(local.count), remote streams \(remote.count)")
    } else { print("search: nothing") }
}
