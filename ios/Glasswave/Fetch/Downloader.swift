import AVFoundation
import Foundation

// MARK: - File downloads (chunked, resumable-friendly, with progress)

enum Downloader {
    private static let chunk = 4 * 1024 * 1024

    /// Downloads the file; returns its location and extension (videos come back as .m4a audio).
    static func fetch(_ file: AudioFile, progress: @escaping @Sendable (Double) -> Void) async throws -> (URL, String) {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + file.ext)
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }

        if file.hlsPlaylist {
            try await fetchHLS(file, into: handle, progress: progress)
        } else {
            try await fetchRanges(file, into: handle, progress: progress)
        }
        try? handle.close()
        if file.extractAudio {
            let audio = try await extractAudio(from: out, tags: file.tags)
            try? FileManager.default.removeItem(at: out)
            return (audio, "m4a")
        }
        if file.remux || file.tags != nil, file.ext == "m4a",
           let fixed = try? await remux(out, duration: file.remux ? file.duration : nil, tags: file.tags) {
            try? FileManager.default.removeItem(at: out)
            return (fixed, file.ext)
        }
        return (out, file.ext)
    }

    /// Rewrites a fragmented (DASH) m4a into a regular one without re-encoding.
    /// AVFoundation reads such YouTube files with twice their length; trimming to the real length fixes it.
    static func remux(_ file: URL, duration: Double?, tags: FileTags? = nil) async throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let asset = AVURLAsset(url: file)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw FetchError.message("remux")
        }
        session.outputURL = out
        session.outputFileType = .m4a
        if let duration, duration > 0 {
            session.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 44100))
        }
        if let tags { session.metadata = await metadata(tags) }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: out)
            throw FetchError.message("remux: \(session.error?.localizedDescription ?? "")")
        }
        return out
    }

    /// Keeps only the sound of a video file, without re-encoding when possible.
    /// iTunes-style tags (title, artist, album, cover) for an m4a export.
    static func metadata(_ tags: FileTags) async -> [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ value: (NSCopying & NSObjectProtocol)?) -> AVMetadataItem? {
            guard let value else { return nil }
            let m = AVMutableMetadataItem()
            m.identifier = id
            m.value = value
            m.extendedLanguageTag = "und"
            return m
        }
        var art: Data?
        if let url = tags.artwork { art = try? await URLSession.shared.data(from: url).0 }
        return [
            item(.commonIdentifierTitle, tags.title as NSString),
            item(.commonIdentifierArtist, tags.artist as NSString),
            item(.commonIdentifierAlbumName, tags.album.map { $0 as NSString }),
            item(.commonIdentifierArtwork, art.map { $0 as NSData }),
        ].compactMap { $0 }
    }

    static func extractAudio(from video: URL, tags: FileTags? = nil) async throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let asset = AVURLAsset(url: video)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw FetchError.message("Не удалось достать звук из видео.")
        }
        session.outputURL = out
        session.outputFileType = .m4a
        if let tags { session.metadata = await metadata(tags) }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        guard session.status == .completed else {
            throw FetchError.message("Не удалось достать звук из видео: \(session.error?.localizedDescription ?? "ошибка")")
        }
        return out
    }

    private static func fetchRanges(_ file: AudioFile, into handle: FileHandle,
                                    progress: @escaping @Sendable (Double) -> Void) async throws {
        var offset = 0
        var total = file.expectedLength
        while true {
            try Task.checkCancellation()
            var req = URLRequest(url: file.url)
            file.headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
            req.setValue("bytes=\(offset)-\(offset + chunk - 1)", forHTTPHeaderField: "Range")
            let (data, resp) = try await HTTP.session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 200 {  // server ignored Range: this is the whole file
                try handle.write(contentsOf: data)
                progress(1)
                return
            }
            guard http.statusCode == 206 else {
                throw FetchError.message(http.statusCode == 403 ? "Сайт запретил скачивание (403). Попробуйте ещё раз."
                                                                : "Ошибка \(http.statusCode) при скачивании.")
            }
            if total == nil, let range = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = range.lastIndex(of: "/") {
                total = Int(range[range.index(after: slash)...])
            }
            try handle.write(contentsOf: data)
            offset += data.count
            if let total, total > 0 { progress(min(1, Double(offset) / Double(total))) }
            if data.isEmpty || data.count < chunk || (total.map { offset >= $0 } ?? false) { return }
        }
    }

    private static func fetchHLS(_ file: AudioFile, into handle: FileHandle,
                                 progress: @escaping @Sendable (Double) -> Void) async throws {
        let playlist = try await HTTP.text(file.url)
        var segments: [URL] = []
        for raw in playlist.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-KEY"), !line.contains("METHOD=NONE") {
                throw FetchError.message("Этот трек зашифрован — скачать его нельзя.")
            }
            if line.hasPrefix("#EXT-X-MAP"), let r = line.range(of: #"URI="([^"]+)""#, options: .regularExpression) {
                let uri = line[r].dropFirst(5).dropLast()
                if let u = URL(string: String(uri), relativeTo: file.url) { segments.append(u.absoluteURL) }
            } else if !line.isEmpty, !line.hasPrefix("#"), let u = URL(string: line, relativeTo: file.url) {
                segments.append(u.absoluteURL)
            }
        }
        guard !segments.isEmpty else { throw FetchError.message("Пустой поток.") }
        for (i, seg) in segments.enumerated() {
            try Task.checkCancellation()
            let (data, _) = try await HTTP.data(seg)
            try handle.write(contentsOf: data)
            progress(Double(i + 1) / Double(segments.count))
        }
    }
}
