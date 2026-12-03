import Foundation
import Combine

struct UpdateVersion: Comparable {
    let numbers: [Int]
    let tag: String

    init?(_ tag: String) {
        let clean = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var values: [Int] = []
        for part in parts {
            guard (1...5).contains(part.count), part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(part) else { return nil }
            values.append(value)
        }
        self.numbers = values + Array(repeating: 0, count: 3 - values.count)
        self.tag = tag
    }

    static func == (a: Self, b: Self) -> Bool { a.numbers == b.numbers }
    static func < (a: Self, b: Self) -> Bool { a.numbers.lexicographicallyPrecedes(b.numbers) }

    var display: String { tag.hasPrefix("v") ? String(tag.dropFirst()) : tag }
}

final class UpdateChecker: ObservableObject {
    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }
    private struct Tag: Decodable { let name: String }

    enum Result {
        case idle, checking, current, available(UpdateVersion, isRelease: Bool), unavailable, failed
    }

    @Published private(set) var result = Result.idle
    @Published private(set) var automatic: Bool
    private let current: UpdateVersion?
    private let defaults: UserDefaults
    private let enabledKey = "ClipDeck.updateChecks.v1"
    private let api = "https://api.github.com/repos/Ensys34/ClipDeck"
    private let project = "https://github.com/Ensys34/ClipDeck"
    private var timer: Timer?
    private var lastAttempt: Date?
    private var checkedOK = false
    private let session: URLSession
    var changed: () -> Void = {}

    init(current: String, defaults: UserDefaults = .standard) {
        self.current = UpdateVersion(current)
        self.defaults = defaults
        self.automatic = defaults.object(forKey: enabledKey) as? Bool ?? true
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: config)
    }

    var status: String {
        switch result {
        case .idle: return "Проверка на GitHub"
        case .checking: return "Проверяю…"
        case .current: return "Установлена последняя версия"
        case .available(let version, _): return "Доступна версия \(version.display)"
        case .unavailable: return "Обновления пока недоступны без публичного GitHub-репозитория."
        case .failed: return "Не удалось проверить. Попробуй ещё раз."
        }
    }
    var isChecking: Bool { if case .checking = result { return true }; return false }
    var isAvailable: Bool { if case .available = result { return true }; return false }
    var url: URL? {
        if case .available(let version, let isRelease) = result, isRelease {
            return URL(string: "\(project)/releases/tag/\(version.tag)")
        }
        if isAvailable { return URL(string: "\(project)/tags") }
        return nil
    }

    func start() {
        checkIfDue()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.checkIfDue() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func stop() { timer?.invalidate(); timer = nil }
    func setAutomatic(_ enabled: Bool) {
        automatic = enabled
        defaults.set(enabled, forKey: enabledKey)
        if enabled { checkIfDue() }
    }
    private func checkIfDue() {
        guard automatic else { return }
        let minInterval = checkedOK ? 86400.0 : 3600.0
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < minInterval { return }
        check()
    }
    func check() {
        guard !isChecking, let current else { return }
        lastAttempt = Date()
        set(.checking)
        request("/releases/latest") { [weak self] code, data in
            guard let self else { return }
            if code == 200, let data, let release = try? JSONDecoder().decode(Release.self, from: data),
               !release.draft, !release.prerelease, let version = UpdateVersion(release.tag_name) {
                if version > current { self.set(.available(version, isRelease: true)) }
                else { self.checkTags(against: current) }
            } else if code == 404 {
                self.checkTags(against: current)
            } else { self.set(.failed) }
        }
    }

    private func checkTags(against current: UpdateVersion) {
        request("/tags?per_page=30") { [weak self] code, data in
            guard let self else { return }
            if code == 404 { self.set(.unavailable); return }
            guard code == 200, let data, let tags = try? JSONDecoder().decode([Tag].self, from: data) else {
                self.set(.failed); return
            }
            if let newest = tags.compactMap({ UpdateVersion($0.name) }).max(), newest > current {
                self.set(.available(newest, isRelease: false))
            } else { self.set(.current) }
        }
    }
    private func set(_ result: Result) {
        self.result = result
        switch result {
        case .current, .available: checkedOK = true
        case .failed, .unavailable: checkedOK = false
        default: break
        }
        changed()
    }
    private func request(_ path: String, completion: @escaping (Int, Data?) -> Void) {
        guard let url = URL(string: api + path) else { completion(0, nil); return }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ClipDeck", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { data, response, error in
            let http = response as? HTTPURLResponse
            let expected = http?.url?.scheme == "https" && http?.url?.host == "api.github.com"
            DispatchQueue.main.async {
                completion(error == nil && expected ? (http?.statusCode ?? 0) : 0, data)
            }
        }.resume()
    }
}

func testUpdateVersion() {
    precondition(UpdateVersion("1.4") == UpdateVersion("v1.4.0"))
    precondition(UpdateVersion("v1.10.0")! > UpdateVersion("1.9.99")!)
    precondition(UpdateVersion("1.4.1")! > UpdateVersion("v1.4.0")!)
    precondition(UpdateVersion("v1.5.0-beta.1") == nil)
    precondition(UpdateVersion("v1.5.0/anything") == nil)
    precondition(UpdateVersion("v1.00000000000000000015.0") == nil)
}
