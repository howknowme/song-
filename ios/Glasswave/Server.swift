import Foundation
import Observation

/// Connection to the Glasswave server running on the user's computer.
@Observable
@MainActor
final class Server {
    enum Status: Equatable {
        case notConfigured
        case connecting
        case online
        case offline(String)
    }

    private(set) var baseURL: URL?
    private(set) var token: String = ""
    private(set) var jobs: [Job] = []
    private(set) var status: Status = .notConfigured
    /// Links shared while the computer was unreachable; sent automatically later.
    private(set) var pendingCount = SharedConfig.pending.count

    private var pollTask: Task<Void, Never>?
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    var isConfigured: Bool { baseURL != nil }
    var hasActiveJobs: Bool { jobs.contains { $0.isActive } }
    var displayAddress: String {
        guard let url = baseURL else { return "—" }
        return url.host().map { host in url.port.map { "\(host):\($0)" } ?? host } ?? url.absoluteString
    }

    init() {
        SharedConfig.migrateIfNeeded()
        if let url = SharedConfig.baseURL {
            baseURL = url
            token = SharedConfig.token
            status = .connecting
        }
        if let data = UserDefaults.standard.data(forKey: "server.jobsCache"),
           let cached = try? JSONDecoder().decode(ServerState.self, from: data) {
            jobs = cached.jobs
        }
    }

    // MARK: Pairing

    /// Accepts the link shown by Glasswave on the computer: http://192.168.1.5:8765/?t=TOKEN
    @discardableResult
    func configure(pairLink raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: text),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              comps.host?.isEmpty == false
        else { return false }
        let t = comps.queryItems?.first(where: { $0.name == "t" })?.value ?? ""
        comps.path = ""
        comps.query = nil
        comps.fragment = nil
        guard let base = comps.url else { return false }

        baseURL = base
        token = t
        SharedConfig.saveServer(base: base, token: t)
        status = .connecting
        Task { await refresh() }
        startPolling()
        return true
    }

    func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        baseURL = nil
        token = ""
        jobs = []
        status = .notConfigured
        SharedConfig.saveServer(base: nil, token: nil)
        UserDefaults.standard.removeObject(forKey: "server.jobsCache")
    }

    // MARK: Polling

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.isConfigured { await self.refresh() }
                let delay: Double = self.hasActiveJobs ? 1.0 : 4.0
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh() async {
        guard isConfigured else { return }
        do {
            let data = try await request("/api/state")
            let state = try JSONDecoder().decode(ServerState.self, from: data)
            if state.jobs != jobs { jobs = state.jobs }
            status = .online
            UserDefaults.standard.set(data, forKey: "server.jobsCache")
        } catch {
            status = .offline(Self.describe(error))
        }
    }

    // MARK: Links shared from other apps

    func reloadPending() { pendingCount = SharedConfig.pending.count }

    // MARK: Actions

    func add(url: String, format: String) async throws {
        _ = try await request("/api/jobs", method: "POST", body: ["url": url, "format": format])
        await refresh()
    }

    func perform(_ action: String, job: String, deleteFiles: Bool = false) async throws {
        let body: [String: Any] = deleteFiles ? ["files": true] : [:]
        _ = try await request("/api/jobs/\(job)/\(action)", method: "POST", body: body)
        await refresh()
    }

    /// Direct file URL (token in query, so AVPlayer and URLSession can both use it).
    func fileURL(trackID: String) -> URL? {
        guard let base = baseURL,
              var comps = URLComponents(url: base.appendingPathComponent("api/file/\(trackID)"),
                                        resolvingAgainstBaseURL: false)
        else { return nil }
        comps.queryItems = [URLQueryItem(name: "t", value: token)]
        return comps.url
    }

    // MARK: Networking

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Data {
        guard let base = baseURL else { throw ServerError.message("Сначала подключитесь к компьютеру.") }
        var req = URLRequest(url: base.appendingPathComponent(String(path.dropFirst())))
        req.httpMethod = method
        req.setValue(token, forHTTPHeaderField: "X-Token")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw ServerError.message("Компьютер не ответил.") }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw ServerError.message(msg ?? "Компьютер ответил ошибкой \(http.statusCode).")
        }
        return data
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? ServerError { return e.localizedDescription }
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "Нет сети. Офлайн-треки по-прежнему доступны."
            case .timedOut, .cannotConnectToHost, .cannotFindHost:
                return "Компьютер не отвечает. Проверьте, что Glasswave запущен и iPhone в той же сети."
            default: break
            }
        }
        return error.localizedDescription
    }
}

enum ServerError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}
