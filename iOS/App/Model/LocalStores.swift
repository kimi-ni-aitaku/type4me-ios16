import Foundation

/// Serialized background disk writer for small JSON stores so `@MainActor`
/// never stalls on synchronous JSON encoding or atomic APFS writes.
enum AsyncJSONStore {
    private static let queue = DispatchQueue(label: "com.type4me.ios.jsonstore", qos: .utility)

    static let appSupportDirectory: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func saveAsync<T: Encodable & Sendable>(_ value: T, to url: URL) {
        queue.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var date = Date()
    var mode: DictationMode
    var rawText: String
    var finalText: String
    var delivered: Delivery
    var note: String?

    enum Delivery: String, Codable, Sendable {
        case inserted
        case copied
        case failed
    }
}

/// Recent dictations with pre-computed summary metrics and off-main-thread persistence.
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var todayCharacterCount = 0
    @Published private(set) var totalCharacterCount = 0
    @Published private(set) var deliveredCount = 0

    private let limit = 300
    private let fileURL = AsyncJSONStore.appSupportDirectory.appendingPathComponent("history.json")

    init() {
        entries = AsyncJSONStore.load([HistoryEntry].self, from: fileURL) ?? []
        recomputeStats()
    }

    func add(_ entry: HistoryEntry) {
        entries.insert(entry, at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        recomputeStats()
        AsyncJSONStore.saveAsync(entries, to: fileURL)
    }

    func update(id: UUID, delivery: HistoryEntry.Delivery) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].delivered = delivery
        recomputeStats()
        AsyncJSONStore.saveAsync(entries, to: fileURL)
    }

    func delete(id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries.remove(at: index)
        recomputeStats()
        AsyncJSONStore.saveAsync(entries, to: fileURL)
    }

    func clear() {
        entries.removeAll()
        recomputeStats()
        AsyncJSONStore.saveAsync(entries, to: fileURL)
    }

    func refreshDayRollover() {
        recomputeStats()
    }

    private func recomputeStats() {
        let calendar = Calendar.current
        var today = 0
        var total = 0
        var count = 0
        for entry in entries where entry.delivered != .failed {
            let len = entry.finalText.count
            total += len
            count += 1
            if calendar.isDateInToday(entry.date) {
                today += len
            }
        }
        todayCharacterCount = today
        totalCharacterCount = total
        deliveredCount = count
    }
}

/// In-app session diagnostics log mirrored into `SharedLog`.
@MainActor
final class DiagnosticsLog: ObservableObject {
    struct Line: Identifiable, Equatable {
        let id = UUID()
        let date = Date()
        let text: String
    }

    @Published private(set) var lines: [Line] = []

    func add(_ text: String) {
        lines.insert(Line(text: text), at: 0)
        if lines.count > 120 { lines.removeLast() }
        SharedLog.add(text)
    }
}

enum AppSettings {
    private enum Key {
        static let timeout = "sessionTimeoutMinutes"
        static let onboarded = "onboardingCompleted"
        static let aiConsent = "aiSharingConsent"
        static let syncedFromMac = "syncedFromMac"
        static let asrUID = "asrUID"
    }

    static var aiConsentKeys: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Key.aiConsent) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: Key.aiConsent) }
    }

    static var sessionTimeoutMinutes: Int {
        get { UserDefaults.standard.object(forKey: Key.timeout) as? Int ?? 240 }
        set { UserDefaults.standard.set(newValue, forKey: Key.timeout) }
    }

    static var syncedFromMac: Bool {
        get { UserDefaults.standard.bool(forKey: Key.syncedFromMac) || ConfigStore.meta?.sourceName != nil }
        set { UserDefaults.standard.set(newValue, forKey: Key.syncedFromMac) }
    }

    static var onboardingCompleted: Bool {
        get { UserDefaults.standard.bool(forKey: Key.onboarded) }
        set { UserDefaults.standard.set(newValue, forKey: Key.onboarded) }
    }

    static var asrUID: String {
        if let saved = UserDefaults.standard.string(forKey: Key.asrUID) { return saved }
        let uid = UUID().uuidString
        UserDefaults.standard.set(uid, forKey: Key.asrUID)
        return uid
    }
}
