import Type4MeCorrectionCore
import UIKit

/// Focused editing, UTF-16 cursor arithmetic, unified Undo/Redo, and clipboard
/// suggestion logic extracted out of `KeyboardModel`.
@MainActor
final class TextEditEngine {
    enum UndoItem {
        case insertion(text: String, replaced: String?)
        case cleared(text: String, documentID: UUID, anchor: String)
        case correction(old: String, new: String, starts: [Int])
    }

    enum RedoItem {
        case insertion(text: String, replaced: String?, documentID: UUID, anchor: String)
        case clear(documentID: UUID)
    }

    private(set) var undoItem: UndoItem?
    private(set) var redoItem: RedoItem?
    private(set) var isApplying = false
    private var recentDeletions: [String] = []

    var canUndo: Bool { undoItem != nil }
    var canRedo: Bool { redoItem != nil }

    private static let anchorLength = 24
    private static let clearWindowLimit = 400
    private static let deletionMemory = 120

    // MARK: - Field Context & Sensitivity

    private static let sensitiveRawTypes: Set<String> = [
        UITextContentType.password.rawValue,
        UITextContentType.newPassword.rawValue,
        UITextContentType.oneTimeCode.rawValue,
        UITextContentType.creditCardNumber.rawValue,
        "credit-card-security-code",
        "credit-card-expiration",
        "credit-card-expiration-month",
        "credit-card-expiration-year",
    ]

    private static let digitPads: Set<UIKeyboardType> = [.numberPad, .decimalPad, .asciiCapableNumberPad]

    func isSensitive(_ proxy: UITextDocumentProxy?) -> Bool {
        guard let proxy else { return true }
        if proxy.isSecureTextEntry == true { return true }
        if let raw = proxy.textContentType?.rawValue, Self.sensitiveRawTypes.contains(raw) { return true }
        if let kb = proxy.keyboardType, Self.digitPads.contains(kb) { return true }
        return false
    }

    func contextWindow(for proxy: UITextDocumentProxy, dropBefore: Int = 0) -> (before: String, after: String) {
        guard SharedSettings.intelliSenseContext else { return ("", "") }
        let rawBefore = proxy.documentContextBeforeInput ?? ""
        let trimmedBefore = dropBefore > 0 ? String(rawBefore.dropLast(dropBefore)) : rawBefore
        return (
            String(trimmedBefore.suffix(FieldContext.beforeLimit)),
            String((proxy.documentContextAfterInput ?? "").prefix(FieldContext.afterLimit))
        )
    }

    func fieldContext(for proxy: UITextDocumentProxy?) -> FieldContext? {
        guard let proxy else { return nil }
        var field = FieldContext(
            keyboardType: (proxy.keyboardType ?? .default).rawValue,
            returnKeyType: (proxy.returnKeyType ?? .default).rawValue,
            textContentType: proxy.textContentType?.rawValue
        )
        if isSensitive(proxy) {
            field.isSensitive = true
            return field
        }
        let ctx = contextWindow(for: proxy)
        field.before = ctx.before
        field.after = ctx.after
        return field
    }

    // MARK: - Basic Edits

    func recordInsertion(_ text: String, replacing replaced: String?) {
        undoItem = .insertion(text: text, replaced: replaced)
        redoItem = nil
    }

    func invalidateHistory() {
        undoItem = nil
        redoItem = nil
    }

    func clearRedo() {
        redoItem = nil
    }

    func deleteBackward(proxy: UITextDocumentProxy) {
        guard !isApplying else { return }
        let selected = proxy.selectedText ?? ""
        let removed = selected.isEmpty ? (proxy.documentContextBeforeInput?.last.map(String.init) ?? "") : selected
        if !removed.isEmpty {
            recentDeletions.append(removed)
            if recentDeletions.count > Self.deletionMemory { recentDeletions.removeFirst() }
        }
        proxy.deleteBackward()
        invalidateHistory()
    }

    func purgeCaches() {
        recentDeletions.removeAll(keepingCapacity: false)
        Self.clipboardCache = nil
    }

    // MARK: - Undo / Redo

    func performUndo(proxy: UITextDocumentProxy) async -> (ok: Bool, message: String) {
        guard !isApplying, let item = undoItem else { return (false, "") }
        switch item {
        case .insertion(let text, let replaced):
            let before = proxy.documentContextBeforeInput ?? ""
            guard before.hasSuffix(text) else {
                invalidateHistory()
                return (false, L("光标位置已变，无法撤销", "Cursor moved; can't undo"))
            }
            for _ in 0..<text.count { proxy.deleteBackward() }
            let restore = replaced ?? ""
            if !restore.isEmpty { proxy.insertText(restore) }
            undoItem = nil
            redoItem = .insertion(
                text: text,
                replaced: replaced,
                documentID: proxy.documentIdentifier,
                anchor: String((before.dropLast(text.count) + restore).suffix(Self.anchorLength))
            )
            return (true, L("已撤销 · 可重做", "Undone · Redo available"))

        case .cleared(let text, let docID, let anchor):
            let before = proxy.documentContextBeforeInput ?? ""
            guard proxy.documentIdentifier == docID,
                  String(before.suffix(Self.anchorLength)) == anchor
            else {
                invalidateHistory()
                return (false, L("光标位置已变，无法撤销", "Cursor moved; can't undo"))
            }
            proxy.insertText(text)
            undoItem = nil
            redoItem = .clear(documentID: docID)
            return (true, L("已恢复清空内容", "Restored cleared text"))

        case .correction(let old, let new, let starts):
            guard (proxy.documentContextBeforeInput ?? "").hasSuffix(new) else {
                invalidateHistory()
                return (false, L("光标位置已变，无法撤销", "Cursor moved; can't undo"))
            }
            isApplying = true
            defer { isApplying = false }
            let delta = new.utf16.count - old.utf16.count
            let nowOffsets = starts.map { start in
                start + delta * starts.filter { $0 < start }.count
            }
            let mainStart = delta * starts.filter { $0 < 0 }.count
            var cursor = mainStart + new.utf16.count
            for start in nowOffsets.sorted(by: >) {
                guard await swap(new, for: old, endingAtUTF16: start + new.utf16.count, cursorUTF16: &cursor, proxy: proxy) else { break }
            }
            proxy.adjustTextPosition(byCharacterOffset: old.utf16.count - cursor)
            undoItem = nil
            return (true, L("已撤销纠正", "Correction undone"))
        }
    }

    func performRedo(proxy: UITextDocumentProxy) async -> (ok: Bool, message: String) {
        guard !isApplying, let item = redoItem else { return (false, "") }
        switch item {
        case .clear(let docID):
            redoItem = nil
            guard proxy.documentIdentifier == docID else {
                return (false, L("输入框已变，无法重做", "Field changed; can't redo"))
            }
            let ok = await clearField(proxy: proxy)
            return (ok, ok ? L("已重新清空", "Cleared again") : "")

        case .insertion(let text, let replaced, let docID, let anchor):
            let before = proxy.documentContextBeforeInput ?? ""
            let restore = replaced ?? ""
            guard proxy.documentIdentifier == docID,
                  String(before.suffix(Self.anchorLength)) == anchor,
                  before.hasSuffix(restore)
            else {
                invalidateHistory()
                return (false, L("光标位置已变，无法重做", "Cursor moved; can't redo"))
            }
            for _ in 0..<restore.count { proxy.deleteBackward() }
            proxy.insertText(text)
            recordInsertion(text, replacing: replaced)
            return (true, L("已重做", "Redone"))
        }
    }

    // MARK: - Clear Field

    func clearAll(afterDeleting deletes: Int, proxy: UITextDocumentProxy) async -> Bool {
        guard !isApplying else { return false }
        let putBack = recentDeletions.suffix(min(deletes, 12)).reversed().joined()
        recentDeletions.removeAll()
        return await clearField(puttingBack: putBack, proxy: proxy)
    }

    private func clearField(puttingBack pressed: String = "", proxy: UITextDocumentProxy) async -> Bool {
        isApplying = true
        defer { isApplying = false }
        let docID = proxy.documentIdentifier

        if !pressed.isEmpty {
            proxy.insertText(pressed)
            _ = await settled { (proxy.documentContextBeforeInput ?? "").hasSuffix(pressed) }
        }
        for _ in 0..<Self.clearWindowLimit {
            let after = proxy.documentContextAfterInput ?? ""
            guard !after.isEmpty else { break }
            proxy.adjustTextPosition(byCharacterOffset: after.utf16.count)
            guard await settled({ (proxy.documentContextAfterInput ?? "") != after }) else { break }
        }
        var cleared = ""
        for _ in 0..<Self.clearWindowLimit {
            let before = proxy.documentContextBeforeInput ?? ""
            guard !before.isEmpty else { break }
            for _ in 0..<before.count { proxy.deleteBackward() }
            cleared = before + cleared
            guard await settled({ (proxy.documentContextBeforeInput ?? "") != before }) else { break }
        }
        guard !cleared.isEmpty else { return false }

        undoItem = .cleared(
            text: cleared,
            documentID: docID,
            anchor: String((proxy.documentContextBeforeInput ?? "").suffix(Self.anchorLength))
        )
        redoItem = nil
        return true
    }

    // MARK: - Multi-Occurrence UTF-16 Safe Correction

    func applyCorrection(
        outcome: CorrectionOutcome,
        request: CorrectionRequest,
        again: Bool,
        startDocumentID: UUID?,
        proxy: UITextDocumentProxy
    ) async -> (appliedCount: Int, copiedFallback: Bool) {
        let old = request.selected
        let new = outcome.replacement
        let inPlace = again
            ? (proxy.selectedText ?? "").isEmpty && (proxy.documentContextBeforeInput ?? "").hasSuffix(old)
            : proxy.selectedText == old

        guard proxy.documentIdentifier == startDocumentID, inPlace else {
            UIPasteboard.general.string = new
            ClipboardMemory.handledCount = UIPasteboard.general.changeCount
            return (0, true)
        }

        isApplying = true
        defer { isApplying = false }

        if again {
            for _ in 0..<old.count { proxy.deleteBackward() }
        }
        proxy.insertText(new)

        // Convert character offsets returned by `CorrectionOccurrences` into UTF-16 code-unit
        // offsets so emoji / surrogate pairs never corrupt surrounding text.
        let deltaUTF16 = new.utf16.count - old.utf16.count
        var cursorUTF16 = new.utf16.count
        var changedUTF16Starts = [0]

        let others = CorrectionOccurrences.find(before: request.before, after: request.after, matching: old)
            .filter { outcome.also.contains($0.number) }
            .sorted { $0.offset > $1.offset }

        for other in others {
            guard let utf16Start = utf16Offset(forCharOffset: other.offset, before: request.before, after: request.after, selected: old) else {
                continue
            }
            let adjustedStart = utf16Start > 0 ? utf16Start + deltaUTF16 : utf16Start
            guard await swap(old, for: new, endingAtUTF16: adjustedStart + old.utf16.count, cursorUTF16: &cursorUTF16, proxy: proxy) else {
                break
            }
            changedUTF16Starts.append(utf16Start)
        }

        let finalEnd = new.utf16.count + deltaUTF16 * changedUTF16Starts.filter { $0 < 0 }.count
        proxy.adjustTextPosition(byCharacterOffset: finalEnd - cursorUTF16)

        undoItem = .correction(old: old, new: new, starts: changedUTF16Starts)
        redoItem = nil
        return (changedUTF16Starts.count, false)
    }

    private func utf16Offset(forCharOffset offset: Int, before: String, after: String, selected: String) -> Int? {
        if offset < 0 {
            let dist = -offset
            guard dist <= before.count else { return nil }
            let idx = before.index(before.endIndex, offsetBy: -dist)
            return -before[idx...].utf16.count
        } else if offset >= selected.count {
            let afterChars = offset - selected.count
            guard afterChars <= after.count else { return nil }
            let idx = after.index(after.startIndex, offsetBy: afterChars)
            return selected.utf16.count + after[..<idx].utf16.count
        }
        return nil
    }

    private func swap(
        _ old: String,
        for new: String,
        endingAtUTF16 end: Int,
        cursorUTF16: inout Int,
        proxy: UITextDocumentProxy
    ) async -> Bool {
        if end != cursorUTF16 {
            proxy.adjustTextPosition(byCharacterOffset: end - cursorUTF16)
            cursorUTF16 = end
        }
        guard await settled({ (proxy.documentContextBeforeInput ?? "").hasSuffix(old) }) else { return false }
        for _ in 0..<old.count { proxy.deleteBackward() }
        proxy.insertText(new)
        cursorUTF16 = end - old.utf16.count + new.utf16.count
        return true
    }

    private func settled(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<15 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    // MARK: - Clipboard Suggestions

    private static let clipboardFreshness: TimeInterval = 180
    private static var clipboardCache: (count: Int, text: String)?

    enum ClipboardMemory {
        static var handledCount: Int? {
            get { SharedContainer.defaults?.object(forKey: "keyboardClipboardHandled") as? Int }
            set { SharedContainer.defaults?.set(newValue, forKey: "keyboardClipboardHandled") }
        }
        static var seenCount: Int? {
            get { SharedContainer.defaults?.object(forKey: "keyboardClipboardSeenCount") as? Int }
            set { SharedContainer.defaults?.set(newValue, forKey: "keyboardClipboardSeenCount") }
        }
        static var readCount: Int? {
            get { SharedContainer.defaults?.object(forKey: "keyboardClipboardReadCount") as? Int }
            set { SharedContainer.defaults?.set(newValue, forKey: "keyboardClipboardReadCount") }
        }
        static var hiddenAt: Date? {
            get { SharedContainer.defaults?.object(forKey: "keyboardClipboardHiddenAt") as? Date }
            set { SharedContainer.defaults?.set(newValue, forKey: "keyboardClipboardHiddenAt") }
        }
        static var seenAt: Date? {
            get { SharedContainer.defaults?.object(forKey: "keyboardClipboardSeenAt") as? Date }
            set { SharedContainer.defaults?.set(newValue, forKey: "keyboardClipboardSeenAt") }
        }
    }

    func resolveClipboardSuggestion(
        onScreen: Bool,
        currentCount: Int?,
        proxy: UITextDocumentProxy?
    ) -> (text: String, count: Int)? {
        let pasteboard = UIPasteboard.general
        let count = pasteboard.changeCount
        if count == currentCount { return nil }
        guard let handled = ClipboardMemory.handledCount else {
            ClipboardMemory.handledCount = count
            return nil
        }
        guard count != handled else { return nil }
        if ClipboardMemory.seenCount != count {
            let recent = onScreen || ClipboardMemory.hiddenAt.map {
                Date().timeIntervalSince($0) < Self.clipboardFreshness
            } ?? false
            guard recent else {
                ClipboardMemory.handledCount = count
                return nil
            }
            ClipboardMemory.seenCount = count
            ClipboardMemory.seenAt = Date()
        }
        guard let seenAt = ClipboardMemory.seenAt,
              Date().timeIntervalSince(seenAt) < Self.clipboardFreshness,
              !isSensitive(proxy)
        else { return nil }

        let text: String
        if let cached = Self.clipboardCache, cached.count == count {
            text = cached.text
        } else {
            guard ClipboardMemory.readCount != count,
                  pasteboard.hasStrings,
                  !pasteboard.types.contains("org.nspasteboard.ConcealedType")
            else { return nil }
            ClipboardMemory.readCount = count
            guard let read = pasteboard.string else { return nil }
            Self.clipboardCache = (count, read)
            text = read
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (text, count)
    }

    func markClipboardHandled(_ count: Int) {
        ClipboardMemory.handledCount = count
        Self.clipboardCache = nil
    }
}
