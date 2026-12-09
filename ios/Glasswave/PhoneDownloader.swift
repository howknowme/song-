import Foundation
import Observation
import UIKit

struct PhoneTrack: Codable, Identifiable, Hashable {
    enum Status: String, Codable { case queued, downloading, done, failed, cancelled }
    let id: String
    var item: ResolvedItem
    var status: Status = .queued
    var progress: Double = 0
    var error: String?
}

struct PhoneJob: Codable, Identifiable, Hashable {
    enum Status: String, Codable { case resolving, downloading, done, failed, cancelled }
    let id: String
    let link: String
    var title: String
    var artist: String
    var thumb: String?
    var isPlaylist: Bool
    var status: Status
    var error: String?
    var tracks: [PhoneTrack]
    let created: Date

    var isActive: Bool { status == .resolving || status == .downloading }
    var doneCount: Int { tracks.filter { $0.status == .done }.count }
    var progress: Double {
        guard !tracks.isEmpty else { return 0 }
        return tracks.reduce(0) { $0 + ($1.status == .done ? 1 : $1.progress) } / Double(tracks.count)
    }
    var failedCount: Int { tracks.filter { $0.status == .failed }.count }
}

/// Downloads songs on the iPhone itself (no computer needed).
@Observable
@MainActor
final class PhoneDownloader {
    private(set) var jobs: [PhoneJob] = []

    @ObservationIgnored weak var library: Library?
    @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private static var stateFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glasswave/phone-jobs.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.stateFile),
           var saved = try? JSONDecoder().decode([PhoneJob].self, from: data) {
            for i in saved.indices where saved[i].isActive {
                saved[i].status = saved[i].tracks.isEmpty ? .resolving : .downloading
                for t in saved[i].tracks.indices where saved[i].tracks[t].status == .downloading {
                    saved[i].tracks[t].status = .queued
                    saved[i].tracks[t].progress = 0
                }
            }
            jobs = saved
        }
    }

    var hasActiveJobs: Bool { jobs.contains { $0.isActive } }

    /// Continue downloads that were interrupted when the app was closed.
    func resumeInterrupted() {
        for job in jobs where job.isActive && running[job.id] == nil { start(job.id) }
    }

    // MARK: Public actions

    func add(_ link: String) {
        let job = PhoneJob(id: "p" + UUID().uuidString.prefix(10).lowercased(), link: link, title: link, artist: "",
                           thumb: nil, isPlaylist: false, status: .resolving, error: nil, tracks: [], created: Date())
        jobs.insert(job, at: 0)
        persist()
        start(job.id)
    }

    func cancel(_ id: String) {
        running[id]?.cancel()
        running[id] = nil
        update(id) { job in
            job.status = .cancelled
            for i in job.tracks.indices where job.tracks[i].status != .done {
                job.tracks[i].status = .cancelled
                job.tracks[i].progress = 0
            }
        }
        persist()
    }

    func retry(_ id: String) {
        guard running[id] == nil else { return }
        update(id) { job in
            job.error = nil
            job.status = job.tracks.isEmpty ? .resolving : .downloading
            for i in job.tracks.indices where job.tracks[i].status != .done {
                job.tracks[i].status = .queued
                job.tracks[i].error = nil
            }
        }
        persist()
        start(id)
    }

    func remove(_ id: String) {
        running[id]?.cancel()
        running[id] = nil
        jobs.removeAll { $0.id == id }
        persist()
    }

    func clearFinished() {
        jobs.removeAll { $0.status == .done && $0.failedCount == 0 }
        persist()
    }

    // MARK: Work

    private func start(_ id: String) {
        beginBackgroundTime()
        running[id] = Task { [weak self] in
            await self?.run(id)
            self?.running[id] = nil
            self?.endBackgroundTimeIfIdle()
        }
    }

    private func run(_ id: String) async {
        guard let job = jobs.first(where: { $0.id == id }) else { return }

        if job.tracks.isEmpty {
            do {
                let resolved = try await Resolver.resolve(job.link)
                guard !Task.isCancelled else { return }
                update(id) { j in
                    j.title = resolved.title
                    j.artist = resolved.artist
                    j.thumb = resolved.thumb
                    j.isPlaylist = resolved.isPlaylist
                    j.tracks = resolved.items.enumerated().map { i, item in
                        PhoneTrack(id: "\(id)-\(i)", item: item)
                    }
                    j.status = .downloading
                }
                persist()
            } catch {
                guard !Task.isCancelled else { return }
                update(id) { j in
                    j.status = .failed
                    j.error = Self.describe(error)
                }
                persist()
                return
            }
        }

        let trackIDs = jobs.first(where: { $0.id == id })?.tracks.map(\.id) ?? []
        for trackID in trackIDs {
            guard !Task.isCancelled else { return }
            guard let track = jobs.first(where: { $0.id == id })?.tracks.first(where: { $0.id == trackID }),
                  track.status == .queued || track.status == .failed || track.status == .cancelled else { continue }
            await download(jobID: id, track: track)
        }
        guard !Task.isCancelled else { return }
        update(id) { j in
            let failed = j.failedCount
            if failed == j.tracks.count {
                j.status = .failed
                j.error = j.tracks.first?.error ?? "Не удалось скачать."
            } else {
                j.status = .done
                j.error = failed > 0 ? "Не скачано: \(failed) из \(j.tracks.count)" : nil
            }
        }
        persist()
    }

    private func download(jobID: String, track: PhoneTrack) async {
        updateTrack(jobID, track.id) { $0.status = .downloading; $0.progress = 0.02; $0.error = nil }
        do {
            let (file, item) = try await Resolver.audio(for: track.item)
            try Task.checkCancellation()
            let (tmp, ext) = try await Downloader.fetch(file) { [weak self] p in
                Task { @MainActor in
                    self?.updateTrack(jobID, track.id) { t in
                        if t.status == .downloading { t.progress = 0.05 + p * 0.93 }
                    }
                }
            }
            try Task.checkCancellation()
            guard let library else { throw FetchError.message("Медиатека недоступна.") }
            try await library.store(file: tmp, id: track.id, title: item.title, artist: item.artist,
                                    album: item.album, duration: item.duration, thumb: item.thumb,
                                    ext: ext, jobID: jobID)
            updateTrack(jobID, track.id) { t in
                t.item = item
                t.status = .done
                t.progress = 1
            }
        } catch is CancellationError {
            updateTrack(jobID, track.id) { $0.status = .cancelled; $0.progress = 0 }
        } catch {
            if Task.isCancelled {
                updateTrack(jobID, track.id) { $0.status = .cancelled; $0.progress = 0 }
            } else {
                updateTrack(jobID, track.id) { $0.status = .failed; $0.error = Self.describe(error) }
            }
        }
        persist()
    }

    // MARK: Helpers

    private func update(_ id: String, _ change: (inout PhoneJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    private func updateTrack(_ jobID: String, _ trackID: String, _ change: (inout PhoneTrack) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == jobID }),
              let t = jobs[i].tracks.firstIndex(where: { $0.id == trackID }) else { return }
        change(&jobs[i].tracks[t])
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(jobs) else { return }
        try? data.write(to: Self.stateFile, options: .atomic)
    }

    /// Lets downloads continue for a while after the app goes to the background.
    private func beginBackgroundTime() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Glasswave downloads") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                UIApplication.shared.endBackgroundTask(self.backgroundTask)
                self.backgroundTask = .invalid
            }
        }
    }

    private func endBackgroundTimeIfIdle() {
        guard running.isEmpty, backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? FetchError { return e.localizedDescription }
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost: return "Нет интернета. Загрузка продолжится, если нажать «Повторить»."
            case .timedOut: return "Сайт слишком долго не отвечает."
            default: break
            }
        }
        return error.localizedDescription
    }
}

// MARK: - Choosing where a link is downloaded

extension PhoneDownloader {
    enum Destination: String { case phone, computer }

    /// Phone handles YouTube, YouTube Music, SoundCloud and Spotify; other sites go to the computer.
    func submit(_ link: String, format: String, server: Server, prefer: Destination) async throws -> Destination {
        let phoneCan = Resolver.canHandle(link)
        if phoneCan && (prefer == .phone || !server.isConfigured) {
            add(link)
            return .phone
        }
        guard server.isConfigured else { throw FetchError.unsupported }
        do {
            try await server.add(url: link, format: format)
            return .computer
        } catch let error as ServerError {
            throw error
        } catch {
            if phoneCan {  // computer away, but the phone can do it
                add(link)
                return .phone
            }
            SharedConfig.enqueue(link, format: format)
            server.reloadPending()
            throw FetchError.message("Компьютер недоступен. Ссылка отправится, когда он будет на связи.")
        }
    }
}
