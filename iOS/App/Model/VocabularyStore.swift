import Foundation
import Type4MeTransferCore

/// Hotwords and snippets with O(1) lookup sets and off-main-thread JSON persistence.
@MainActor
final class VocabularyStore: ObservableObject {
    typealias Snippet = Type4MeTransferPayload.Snippet

    static let shared = VocabularyStore()

    @Published private(set) var hotwords: [String] = []
    @Published private(set) var snippets: [Snippet] = []

    private var hotwordSet: Set<String> = []
    private var triggerIndex: [String: Int] = [:]

    private struct Saved: Codable, Sendable {
        var hotwords: [String]
        var snippets: [Snippet]
    }

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? AsyncJSONStore.appSupportDirectory.appendingPathComponent("vocabulary.json")
        if let saved = AsyncJSONStore.load(Saved.self, from: self.fileURL) {
            hotwords = saved.hotwords
            snippets = saved.snippets
            rebuildIndices()
        }
    }

    var isEmpty: Bool { hotwords.isEmpty && snippets.isEmpty }
    var totalCount: Int { hotwords.count + snippets.count }

    func apply(to text: String) -> String {
        guard !snippets.isEmpty else { return text }
        return SnippetPattern.apply(snippets, to: text)
    }

    // MARK: - Hotwords

    @discardableResult
    func addHotword(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.lowercased()
        guard !trimmed.isEmpty, !hotwordSet.contains(key) else { return false }
        hotwords.insert(trimmed, at: 0)
        hotwordSet.insert(key)
        persist()
        return true
    }

    @discardableResult
    func addHotwords(_ words: [String]) -> Int {
        let added = newHotwords(in: words)
        guard !added.isEmpty else { return 0 }
        hotwords.insert(contentsOf: added, at: 0)
        for word in added { hotwordSet.insert(word.lowercased()) }
        persist()
        return added.count
    }

    func newHotwords(in words: [String]) -> [String] {
        var seen = hotwordSet
        return words
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    func deleteHotwords(at offsets: IndexSet) {
        hotwords.remove(atOffsets: offsets)
        hotwordSet = Set(hotwords.map { $0.lowercased() })
        persist()
    }

    func deleteHotword(_ word: String) {
        hotwords.removeAll { $0 == word }
        hotwordSet = Set(hotwords.map { $0.lowercased() })
        persist()
    }

    func containsHotword(_ word: String) -> Bool {
        hotwordSet.contains(word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    // MARK: - Snippets

    @discardableResult
    func saveSnippet(_ snippet: Snippet, replacingTrigger oldTrigger: String? = nil) -> Bool {
        let trigger = snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = snippet.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trigger.isEmpty, !replacement.isEmpty else { return false }

        let newKey = Self.triggerKey(trigger)
        let oldKey = oldTrigger.map(Self.triggerKey)
        if let existingIdx = triggerIndex[newKey], oldKey != newKey {
            _ = existingIdx
            return false
        }

        let cleaned = Snippet(trigger: trigger, replacement: snippet.replacement)
        if let oldKey, let idx = triggerIndex[oldKey] {
            snippets[idx] = cleaned
        } else {
            snippets.insert(cleaned, at: 0)
        }
        rebuildTriggerIndex()
        persist()
        return true
    }

    func deleteSnippet(trigger: String) {
        let key = Self.triggerKey(trigger)
        snippets.removeAll { Self.triggerKey($0.trigger) == key }
        rebuildTriggerIndex()
        persist()
    }

    func deleteSnippets(at offsets: IndexSet) {
        snippets.remove(atOffsets: offsets)
        rebuildTriggerIndex()
        persist()
    }

    // MARK: - Sync (O(N) Indexed Preview & Merge)

    struct MergeCount: Equatable {
        var added = 0
        var updated = 0
    }

    func preview(hotwords incoming: [String]) -> MergeCount {
        var seen = hotwordSet
        let added = incoming.filter {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && seen.insert(trimmed.lowercased()).inserted
        }.count
        return MergeCount(added: added)
    }

    func preview(snippets incoming: [Snippet]) -> MergeCount {
        var count = MergeCount()
        var seenNew = Set<String>()
        for snippet in incoming {
            let key = Self.triggerKey(snippet.trigger)
            guard !key.isEmpty else { continue }
            if let idx = triggerIndex[key] {
                if snippets[idx].replacement != snippet.replacement { count.updated += 1 }
            } else if seenNew.insert(key).inserted {
                count.added += 1
            }
        }
        return count
    }

    func applySync(hotwords incoming: [String], snippets incomingSnippets: [Snippet]) {
        for word in incoming {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = trimmed.lowercased()
            if !trimmed.isEmpty, hotwordSet.insert(key).inserted {
                hotwords.append(trimmed)
            }
        }
        for snippet in incomingSnippets {
            let trigger = snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Self.triggerKey(trigger)
            guard !key.isEmpty else { continue }
            if let idx = triggerIndex[key] {
                snippets[idx].replacement = snippet.replacement
            } else {
                triggerIndex[key] = snippets.count
                snippets.append(Snippet(trigger: trigger, replacement: snippet.replacement))
            }
        }
        persist()
    }

    func clear() {
        hotwords = []
        snippets = []
        hotwordSet.removeAll()
        triggerIndex.removeAll()
        persist()
    }

    static func triggerKey(_ trigger: String) -> String {
        trigger.filter { !$0.isWhitespace }.lowercased()
    }

    private func rebuildIndices() {
        hotwordSet = Set(hotwords.map { $0.lowercased() })
        rebuildTriggerIndex()
    }

    private func rebuildTriggerIndex() {
        triggerIndex.removeAll(keepingCapacity: true)
        for (i, snippet) in snippets.enumerated() {
            triggerIndex[Self.triggerKey(snippet.trigger)] = i
        }
    }

    private func persist() {
        AsyncJSONStore.saveAsync(Saved(hotwords: hotwords, snippets: snippets), to: fileURL)
    }
}
