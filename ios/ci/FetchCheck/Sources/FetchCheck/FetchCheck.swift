import Foundation
import YouTubeKit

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
                print("audio: .\(file.ext) hls=\(file.hlsPlaylist) len=\(file.expectedLength ?? -1) → \(refined.artist) — \(refined.title) \(refined.source)")
                var req = URLRequest(url: file.url)
                req.setValue("bytes=0-524287", forHTTPHeaderField: "Range")
                if file.hlsPlaylist {
                    let text = try await HTTP.text(file.url)
                    print("hls playlist lines: \(text.split(separator: "\n").count)")
                } else {
                    let (data, resp) = try await HTTP.session.data(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    print("download: HTTP \(code), \(data.count) bytes, head=\(data.prefix(8).map { String(format: "%02x", $0) }.joined())")
                    if !(200..<300).contains(code) || data.count < 10_000 { failures += 1 }
                }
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
        print("search hit: \(hit)")
    } else { print("search: nothing") }
}
