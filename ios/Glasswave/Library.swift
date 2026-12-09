import AVFoundation
import Foundation
import Observation
import UIKit

/// Songs stored on the iPhone itself — playable with no network at all.
@Observable
@MainActor
final class Library {
    private(set) var tracks: [OfflineTrack] = []
    /// track id → 0…1 while copying from the computer
    private(set) var saving: [String: Double] = [:]
    private(set) var failed: [String: String] = [:]

    /// Visible in the Files app (UIFileSharingEnabled), under "Glasswave › Музыка".
    static let musicDirectory: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Музыка", isDirectory: true)
    }()

    private static let supportDirectory: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("Glasswave", isDirectory: true)
    }()

    private static var artworkDirectory: URL { supportDirectory.appendingPathComponent("Artwork", isDirectory: true) }
    private static var indexFile: URL { supportDirectory.appendingPathComponent("library.json") }

    private let imageCache = NSCache<NSString, UIImage>()

    init() {
        let fm = FileManager.default
        for dir in [Self.musicDirectory, Self.supportDirectory, Self.artworkDirectory] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if let data = try? Data(contentsOf: Self.indexFile),
           let saved = try? JSONDecoder().decode([OfflineTrack].self, from: data) {
            // Files can be removed from the Files app — keep the index honest.
            tracks = saved.filter { fm.fileExists(atPath: Self.fileURL(for: $0).path) }
        }
    }

    // MARK: Queries

    func contains(_ id: String) -> Bool { tracks.contains { $0.id == id } }
    func track(_ id: String) -> OfflineTrack? { tracks.first { $0.id == id } }
    var totalBytes: Int { tracks.reduce(0) { $0 + $1.size } }

    static func fileURL(for track: OfflineTrack) -> URL {
        musicDirectory.appendingPathComponent(track.fileName)
    }

    static func artworkURL(for id: String) -> URL {
        artworkDirectory.appendingPathComponent("\(id).jpg")
    }

    func artwork(for track: OfflineTrack) -> UIImage? {
        guard track.hasArtwork else { return nil }
        let key = track.id as NSString
        if let img = imageCache.object(forKey: key) { return img }
        guard let img = UIImage(contentsOfFile: Self.artworkURL(for: track.id).path) else { return nil }
        imageCache.setObject(img, forKey: key)
        return img
    }

    // MARK: Saving from the computer

    /// Saves every finished track the phone doesn't have yet.
    func autoSave(jobs: [Job], server: Server) {
        for job in jobs {
            for track in job.doneTracks where !contains(track.id) && saving[track.id] == nil && failed[track.id] == nil {
                Task { await save(track, job: job, server: server) }
            }
        }
    }

    func save(_ track: Track, job: Job, server: Server) async {
        guard track.status == "done", !contains(track.id), saving[track.id] == nil,
              let url = server.fileURL(trackID: track.id) else { return }
        saving[track.id] = 0
        failed[track.id] = nil
        defer { saving[track.id] = nil }

        do {
            let id = track.id
            let tmp = try await Self.download(url) { [weak self] p in
                Task { @MainActor in
                    if self?.saving[id] != nil { self?.saving[id] = p }
                }
            }
            try await store(file: tmp, id: track.id, title: track.displayTitle, artist: track.artist ?? "",
                            album: track.album, duration: track.duration, thumb: track.thumb ?? job.thumb,
                            ext: track.fileExtension, jobID: job.id)
        } catch {
            failed[track.id] = Server.describe(error)
        }
    }

    /// Moves a downloaded audio file into the library (used by both computer and on-phone downloads).
    @discardableResult
    func store(file tmp: URL, id: String, title: String, artist: String, album: String?, duration: Double?,
               thumb: String?, ext: String, jobID: String?) async throws -> OfflineTrack {
        let fm = FileManager.default
        let name = uniqueFileName(base: Self.baseName(artist: artist, title: title), ext: ext)
        let dest = Self.musicDirectory.appendingPathComponent(name)
        try fm.moveItem(at: tmp, to: dest)
        let size = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0

        var duration = duration
        if duration == nil, let d = try? await AVURLAsset(url: dest).load(.duration), d.seconds.isFinite, d.seconds > 0 {
            duration = d.seconds
        }

        var hasArt = false
        if let thumb, let thumbURL = URL(string: thumb),
           let fetched = try? await URLSession.shared.data(from: thumbURL),
           let image = UIImage(data: fetched.0),
           let jpeg = Self.squareThumbnail(image).jpegData(compressionQuality: 0.85) {
            hasArt = (try? jpeg.write(to: Self.artworkURL(for: id))) != nil
        }

        let track = OfflineTrack(id: id, title: title.isEmpty ? "Без названия" : title, artist: artist, album: album,
                                 duration: duration, fileName: name, hasArtwork: hasArt, size: size,
                                 addedAt: Date(), jobID: jobID)
        tracks.removeAll { $0.id == id }
        tracks.append(track)
        persist()
        return track
    }

    func retryFailed() { failed.removeAll() }

    // MARK: Removing

    func delete(_ track: OfflineTrack) {
        try? FileManager.default.removeItem(at: Self.fileURL(for: track))
        try? FileManager.default.removeItem(at: Self.artworkURL(for: track.id))
        imageCache.removeObject(forKey: track.id as NSString)
        tracks.removeAll { $0.id == track.id }
        persist()
    }

    func deleteAll() {
        for t in tracks { delete(t) }
    }

    // MARK: Internals

    private func persist() {
        guard let data = try? JSONEncoder().encode(tracks) else { return }
        try? data.write(to: Self.indexFile, options: .atomic)
    }

    private static func baseName(artist: String, title: String) -> String {
        let raw = (artist.isEmpty ? "" : "\(artist) - ") + (title.isEmpty ? "Трек" : title)
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters)
        let cleaned = raw.components(separatedBy: bad).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((cleaned.isEmpty ? "Трек" : cleaned).prefix(120))
    }

    private func uniqueFileName(base: String, ext: String) -> String {
        let fm = FileManager.default
        var name = "\(base).\(ext)"
        var n = 2
        while fm.fileExists(atPath: Self.musicDirectory.appendingPathComponent(name).path) {
            name = "\(base) (\(n)).\(ext)"
            n += 1
        }
        return name
    }

    private static func squareThumbnail(_ image: UIImage, side: CGFloat = 600) -> UIImage {
        let s = min(image.size.width, image.size.height)
        guard s > 0 else { return image }
        let crop = CGRect(x: (image.size.width - s) / 2, y: (image.size.height - s) / 2, width: s, height: s)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        return renderer.image { _ in
            let scale = side / s
            image.draw(in: CGRect(x: -crop.minX * scale, y: -crop.minY * scale,
                                  width: image.size.width * scale, height: image.size.height * scale))
        }
    }

    /// Downloads to a temp file, reporting progress.
    private nonisolated static func download(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            let holder = ObservationHolder()
            let task = URLSession.shared.downloadTask(with: url) { tmp, response, error in
                holder.observation?.invalidate()
                if let error { cont.resume(throwing: error); return }
                guard let tmp, let http = response as? HTTPURLResponse else {
                    cont.resume(throwing: URLError(.badServerResponse)); return
                }
                guard http.statusCode == 200 else {
                    cont.resume(throwing: ServerError.message(
                        http.statusCode == 404 ? "Файл удалён с компьютера." : "Ошибка \(http.statusCode) при загрузке."))
                    return
                }
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                do {
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    cont.resume(returning: dest)
                } catch {
                    cont.resume(throwing: error)
                }
            }
            holder.observation = task.progress.observe(\.fractionCompleted) { p, _ in
                progress(p.fractionCompleted)
            }
            task.resume()
        }
    }
}

private final class ObservationHolder: @unchecked Sendable {
    var observation: NSKeyValueObservation?
}
