import Foundation

/// Settings and the pending-links queue shared by the app and the Share extension (via an App Group).
enum SharedConfig {
    static let appGroup = "group.app.glasswave.ios"

    /// True when the App Group is really provisioned (the installer must support app groups).
    static var isGroupAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) != nil
    }

    static let defaults: UserDefaults = UserDefaults(suiteName: appGroup) ?? .standard

    enum Key {
        static let base = "server.base"
        static let token = "server.token"
        static let format = "format"
        static let pending = "pendingLinks"
    }

    /// Copies values saved by older versions (plain UserDefaults) into the shared store.
    static func migrateIfNeeded() {
        let standard = UserDefaults.standard
        for key in [Key.base, Key.token, Key.format] where defaults.object(forKey: key) == nil {
            if let value = standard.object(forKey: key) { defaults.set(value, forKey: key) }
        }
    }

    static var baseURL: URL? {
        let raw = defaults.string(forKey: Key.base) ?? UserDefaults.standard.string(forKey: Key.base)
        return raw.flatMap(URL.init(string:))
    }

    static var token: String {
        defaults.string(forKey: Key.token) ?? UserDefaults.standard.string(forKey: Key.token) ?? ""
    }

    static var format: String {
        defaults.string(forKey: Key.format) ?? "m4a"
    }

    static func saveServer(base: URL?, token: String?) {
        for store in [defaults, UserDefaults.standard] {
            if let base { store.set(base.absoluteString, forKey: Key.base) } else { store.removeObject(forKey: Key.base) }
            if let token { store.set(token, forKey: Key.token) } else { store.removeObject(forKey: Key.token) }
        }
    }

    // MARK: Pending links (sent when the computer is reachable)

    struct PendingLink: Codable, Hashable {
        let url: String
        let format: String
        let date: Date
    }

    static var pending: [PendingLink] {
        guard let data = defaults.data(forKey: Key.pending) else { return [] }
        return (try? JSONDecoder().decode([PendingLink].self, from: data)) ?? []
    }

    static func setPending(_ links: [PendingLink]) {
        defaults.set(try? JSONEncoder().encode(links), forKey: Key.pending)
    }

    static func enqueue(_ url: String, format: String) {
        var list = pending
        guard !list.contains(where: { $0.url == url }) else { return }
        list.append(PendingLink(url: url, format: format, date: Date()))
        setPending(list)
    }

    // MARK: Talking to the computer

    /// Sends a link to Glasswave on the computer. Throws a readable error.
    static func send(url: String, format: String) async throws {
        guard let base = baseURL else {
            throw SendError.notPaired
        }
        var req = URLRequest(url: base.appendingPathComponent("api/jobs"))
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        req.setValue(token, forHTTPHeaderField: "X-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["url": url, "format": format])
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw SendError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw SendError.unreachable }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw SendError.rejected(msg ?? "Компьютер ответил ошибкой \(http.statusCode).")
        }
    }

    enum SendError: LocalizedError {
        case notPaired, unreachable, rejected(String)
        var errorDescription: String? {
            switch self {
            case .notPaired: return "Откройте Glasswave и подключите компьютер."
            case .unreachable: return "Компьютер не отвечает."
            case .rejected(let m): return m
            }
        }
    }

    /// Finds the first web link in shared text ("Look at this: https://youtu.be/…").
    static func firstLink(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = URL(string: trimmed), let s = u.scheme?.lowercased(), s == "http" || s == "https" { return trimmed }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return detector.matches(in: trimmed, range: range)
            .compactMap { $0.url }
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }?
            .absoluteString
    }
}
