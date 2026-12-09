import Foundation

// MARK: - File downloads (chunked, resumable-friendly, with progress)

enum Downloader {
    private static let chunk = 4 * 1024 * 1024

    static func fetch(_ file: AudioFile, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + file.ext)
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }

        if file.hlsPlaylist {
            try await fetchHLS(file, into: handle, progress: progress)
        } else {
            try await fetchRanges(file, into: handle, progress: progress)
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
