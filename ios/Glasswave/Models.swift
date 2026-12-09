import Foundation

// MARK: - Server API (mirrors server/glasswave/server.py)

struct ServerState: Decodable {
    let jobs: [Job]
}

struct Job: Decodable, Identifiable, Hashable {
    let id: String
    let url: String
    let format: String?
    let status: String
    let kind: String?
    let title: String?
    let artist: String?
    let thumb: String?
    let error: String?
    let tracks: [Track]
    let created: Double?

    var isActive: Bool { ["queued", "fetching", "downloading"].contains(status) }
    var isPlaylist: Bool { kind == "playlist" }
    var doneTracks: [Track] { tracks.filter { $0.status == "done" } }
    var displayTitle: String { (title?.isEmpty == false ? title : nil) ?? url }

    var progress: Double {
        guard !tracks.isEmpty else { return 0 }
        let sum = tracks.reduce(0.0) { $0 + ($1.status == "done" ? 1 : ($1.progress ?? 0)) }
        return sum / Double(tracks.count)
    }

    var statusText: String {
        switch status {
        case "queued": return "В очереди"
        case "fetching": return "Читаю ссылку…"
        case "downloading":
            if tracks.isEmpty { return "Загрузка…" }
            if isPlaylist { return "\(doneTracks.count) из \(Plural.tracks(tracks.count))" }
            if tracks.first?.status == "converting" { return "Конвертация…" }
            return "\(Int(progress * 100))%"
        case "done":
            if let error { return error }
            return isPlaylist ? "Готово · \(Plural.tracks(doneTracks.count))" : "Готово на компьютере"
        case "cancelled": return "Остановлено"
        default: return error ?? "Ошибка"
        }
    }
}

struct Track: Decodable, Identifiable, Hashable {
    let id: String
    let job: String?
    let title: String?
    let artist: String?
    let album: String?
    let thumb: String?
    let duration: Double?
    let status: String
    let progress: Double?
    let file: String?
    let size: Int?
    let error: String?

    var displayTitle: String { (title?.isEmpty == false ? title : nil) ?? "Без названия" }
    var fileExtension: String {
        let ext = URL(fileURLWithPath: file ?? "").pathExtension
        return ext.isEmpty ? "m4a" : ext
    }
}

// MARK: - Offline library

struct OfflineTrack: Codable, Identifiable, Hashable {
    let id: String          // server track id
    var title: String
    var artist: String
    var album: String?
    var duration: Double?
    var fileName: String
    var hasArtwork: Bool
    var size: Int
    var addedAt: Date
    var jobID: String?
}

// MARK: - Helpers

enum Plural {
    static func tracks(_ n: Int) -> String {
        let m10 = n % 10, m100 = n % 100
        let word: String
        if m10 == 1 && m100 != 11 { word = "трек" }
        else if (2...4).contains(m10) && !(12...14).contains(m100) { word = "трека" }
        else { word = "треков" }
        return "\(n) \(word)"
    }
}

enum Format {
    static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s.isFinite, s > 0 else { return "" }
        let total = Int(s.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func bytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}

struct AudioFormat: Identifiable, Hashable {
    let id: String
    let label: String

    // Opus is left out on purpose: iPhone can't play .opus files from the Files app.
    static let all = [
        AudioFormat(id: "m4a", label: "AAC"),
        AudioFormat(id: "mp3", label: "MP3"),
        AudioFormat(id: "flac", label: "FLAC"),
    ]
}
