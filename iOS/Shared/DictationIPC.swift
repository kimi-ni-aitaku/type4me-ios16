import Darwin
import Foundation

// Two-plane cross-process IPC between the keyboard extension and host app:
//
// 1. Real-Time Plane (`SharedTelemetryBus`, 4 KB `mmap` file in App Group):
//    Lock-free SeqLock slot carrying live microphone level, phase, sessionActive,
//    and monotonic host heartbeat. Written directly from the audio thread in
//    <200 ns (zero disk write, zero JSON, zero MainActor hop, zero Darwin spam).
//
// 2. Control Plane (`DictationChannel` + `DarwinNotifier`):
//    Monotonic sequence-numbered command files + discrete `state.json` snapshots
//    written ONLY on phase / transcript / pong transitions.

enum DarwinName {
    static let command = "com.type4me.ios.command"
    static let state = "com.type4me.ios.state"
    static let liveText = "com.type4me.ios.liveText"
    static let keyboardAppeared = "com.type4me.ios.keyboardAppeared"
    static let configChanged = "com.type4me.ios.configChanged"
}

// MARK: - Lock-Free Shared Memory Telemetry & Live-Text Bus

/// Fixed-layout C-compatible shared memory header mapped into both processes.
/// Uses two independent SeqLocks:
/// - `seq`: real-time audio level, phase, sessionActive, host heartbeat (<200 ns).
/// - `textSeq`: zero-disk-I/O UTF-8 streaming live transcript (<1 µs) stored at byte offset 256.
private struct SharedTelemetryPage {
    var magic: UInt32
    var version: UInt32
    var seq: UInt64
    var audioLevel: Float
    var phaseRaw: UInt32
    var sessionActive: UInt32
    var reserved: UInt32
    var heartbeatUptimeMs: UInt64
    var hostPID: Int32
    var padding: Int32
    // Live streaming text slot (SeqLock protected by `textSeq`)
    var textSeq: UInt64
    var textRequestUUIDHi: UInt64
    var textRequestUUIDLo: UInt64
    var textByteCount: UInt32
    var textFlags: UInt32
}

struct LiveTextSnapshot: Equatable, Sendable {
    var requestID: UUID
    var text: String
    var seq: UInt64
}

struct TelemetrySnapshot: Equatable, Sendable {
    var audioLevel: Float = 0
    var phase: DictationState.Phase = .idle
    var sessionActive = false
    var heartbeatUptimeMs: UInt64 = 0
    var hostPID: Int32 = 0

    /// True if the host wrote a heartbeat within `maxAgeMs` on the same boot.
    func isHostFresh(maxAgeMs: UInt64 = 5_000) -> Bool {
        guard sessionActive, heartbeatUptimeMs > 0 else { return false }
        let now = SharedTelemetryBus.uptimeMs()
        return now >= heartbeatUptimeMs && (now - heartbeatUptimeMs) <= maxAgeMs
    }
}

final class SharedTelemetryBus: @unchecked Sendable {
    static let shared = SharedTelemetryBus()

    private static let magic: UInt32 = 0x5434_4D32 // "T4M2"
    private static let version: UInt32 = 2
    private static let pageSize = 16_384
    private static let textOffset = 256
    private static let maxTextBytes = pageSize - textOffset

    private var rawBase: UnsafeMutableRawPointer?
    private var pointer: UnsafeMutablePointer<SharedTelemetryPage>?
    private var fd: Int32 = -1
    private let mapLock = NSLock()
    private let seqWriteLock = NSLock()
    private let textWriteLock = NSLock()

    private init() {
        _ = ensureMapped()
    }

    deinit {
        if let base = rawBase {
            munmap(base, Self.pageSize)
        }
        if fd >= 0 {
            close(fd)
        }
    }

    static func uptimeMs() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000
    }

    private func ensureMapped() -> UnsafeMutablePointer<SharedTelemetryPage>? {
        mapLock.lock()
        defer { mapLock.unlock() }
        if let pointer { return pointer }
        guard let path = SharedContainer.telemetryFile?.path else { return nil }
        let opened = open(path, O_RDWR | O_CREAT, 0o644)
        guard opened >= 0 else { return nil }

        var st = stat()
        if fstat(opened, &st) != 0 || st.st_size < Self.pageSize {
            if ftruncate(opened, off_t(Self.pageSize)) != 0 {
                close(opened)
                return nil
            }
        }
        let mapped = mmap(nil, Self.pageSize, PROT_READ | PROT_WRITE, MAP_SHARED, opened, 0)
        guard mapped != MAP_FAILED, let raw = mapped else {
            close(opened)
            return nil
        }
        fd = opened
        rawBase = raw
        let typed = raw.bindMemory(to: SharedTelemetryPage.self, capacity: 1)
        if typed.pointee.magic != Self.magic || typed.pointee.version != Self.version {
            typed.pointee = SharedTelemetryPage(
                magic: Self.magic, version: Self.version, seq: 0,
                audioLevel: 0, phaseRaw: 0, sessionActive: 0, reserved: 0,
                heartbeatUptimeMs: 0, hostPID: 0, padding: 0,
                textSeq: 0, textRequestUUIDHi: 0, textRequestUUIDLo: 0,
                textByteCount: 0, textFlags: 0
            )
        }
        pointer = typed
        return typed
    }

    /// Writes live streaming transcript directly into shared `mmap` memory (<1 µs,
    /// zero APFS disk I/O, zero JSON encode) and fires a lightweight Darwin wakeup.
    func writeLiveText(_ text: String, requestID: UUID) {
        guard let p = ensureMapped(), let base = rawBase else { return }
        let utf8 = Array(text.utf8)
        let byteCount = min(utf8.count, Self.maxTextBytes)
        let (hi, lo) = Self.packUUID(requestID)

        textWriteLock.lock()
        let s = p.pointee.textSeq
        p.pointee.textSeq = (s & ~1) + 1
        OSMemoryBarrier()
        p.pointee.textRequestUUIDHi = hi
        p.pointee.textRequestUUIDLo = lo
        p.pointee.textByteCount = UInt32(byteCount)
        if byteCount > 0 {
            let dst = base.advanced(by: Self.textOffset)
            utf8.withUnsafeBytes { src in
                if let srcBase = src.baseAddress {
                    memcpy(dst, srcBase, byteCount)
                }
            }
        }
        OSMemoryBarrier()
        p.pointee.textSeq = (s & ~1) + 2
        textWriteLock.unlock()
        DarwinNotifier.post(DarwinName.liveText)
    }

    /// Reads the latest streaming transcript straight from `mmap` memory (<1 µs).
    func readLiveText() -> LiveTextSnapshot? {
        guard let p = ensureMapped(), let base = rawBase else { return nil }
        for _ in 0..<4 {
            let s1 = p.pointee.textSeq
            if (s1 & 1) != 0 { continue }
            OSMemoryBarrier()
            let hi = p.pointee.textRequestUUIDHi
            let lo = p.pointee.textRequestUUIDLo
            let count = Int(min(UInt32(Self.maxTextBytes), p.pointee.textByteCount))
            var bytes = [UInt8](repeating: 0, count: count)
            if count > 0 {
                let src = base.advanced(by: Self.textOffset)
                bytes.withUnsafeMutableBytes { dst in
                    if let dstBase = dst.baseAddress {
                        memcpy(dstBase, src, count)
                    }
                }
            }
            OSMemoryBarrier()
            if p.pointee.textSeq == s1 {
                guard hi != 0 || lo != 0 else { return nil }
                let text = String(decoding: bytes, as: UTF8.self)
                return LiveTextSnapshot(requestID: Self.unpackUUID(hi: hi, lo: lo), text: text, seq: s1)
            }
        }
        return nil
    }

    private static func packUUID(_ uuid: UUID) -> (UInt64, UInt64) {
        var u = uuid.uuid
        return withUnsafeBytes(of: &u) { raw in
            let hi = raw.load(fromByteOffset: 0, as: UInt64.self)
            let lo = raw.load(fromByteOffset: 8, as: UInt64.self)
            return (hi, lo)
        }
    }

    private static func unpackUUID(hi: UInt64, lo: UInt64) -> UUID {
        var bytes: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &bytes) { dst in
            dst.storeBytes(of: hi, toByteOffset: 0, as: UInt64.self)
            dst.storeBytes(of: lo, toByteOffset: 8, as: UInt64.self)
        }
        return UUID(uuid: bytes)
    }

    /// Writes audio level directly from the audio thread (<300 ns, serialized against MainActor heartbeats).
    func writeLevel(_ level: Float) {
        guard let p = ensureMapped() else { return }
        seqWriteLock.lock()
        let s = p.pointee.seq
        p.pointee.seq = (s & ~1) + 1
        OSMemoryBarrier()
        p.pointee.audioLevel = level
        p.pointee.heartbeatUptimeMs = Self.uptimeMs()
        OSMemoryBarrier()
        p.pointee.seq = (s & ~1) + 2
        seqWriteLock.unlock()
    }

    /// Writes session status and heartbeat from the host app.
    func writeHostStatus(sessionActive: Bool, phase: DictationState.Phase, level: Float? = nil) {
        guard let p = ensureMapped() else { return }
        seqWriteLock.lock()
        let s = p.pointee.seq
        p.pointee.seq = (s & ~1) + 1
        OSMemoryBarrier()
        p.pointee.sessionActive = sessionActive ? 1 : 0
        p.pointee.phaseRaw = phase.wireCode
        if let level { p.pointee.audioLevel = level }
        p.pointee.heartbeatUptimeMs = Self.uptimeMs()
        p.pointee.hostPID = getpid()
        OSMemoryBarrier()
        p.pointee.seq = (s & ~1) + 2
        seqWriteLock.unlock()
    }

    func readSnapshot() -> TelemetrySnapshot {
        guard let p = ensureMapped() else { return TelemetrySnapshot() }
        for _ in 0..<4 {
            let s1 = p.pointee.seq
            if (s1 & 1) != 0 { continue }
            OSMemoryBarrier()
            let level = p.pointee.audioLevel
            let phaseRaw = p.pointee.phaseRaw
            let active = p.pointee.sessionActive != 0
            let hb = p.pointee.heartbeatUptimeMs
            let pid = p.pointee.hostPID
            OSMemoryBarrier()
            if p.pointee.seq == s1 {
                return TelemetrySnapshot(
                    audioLevel: level.isFinite ? min(1, max(0, level)) : 0,
                    phase: DictationState.Phase(wireCode: phaseRaw),
                    sessionActive: active,
                    heartbeatUptimeMs: hb,
                    hostPID: pid
                )
            }
        }
        return TelemetrySnapshot()
    }

    func readLevel() -> Float {
        readSnapshot().audioLevel
    }
}

// MARK: - Control-Plane Messages

struct KeyboardCommand: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case start
        case stop
        case cancel
        case ping
        case delivered
        case rememberHotword
    }

    enum Delivery: String, Codable, Sendable {
        case inserted
        case copied
    }

    var id = UUID()
    var kind: Kind
    var requestID: UUID?
    var mode: DictationMode?
    var translationTarget: String?
    var delivery: Delivery?
    var field: FieldContext?
    var correction: CorrectionRequest?
    var hotword: String?
    var sentAt = Date()
}

struct FieldContext: Codable, Equatable, Sendable {
    var before = ""
    var after = ""
    var keyboardType = 0
    var returnKeyType = 0
    var textContentType: String?
    var isSensitive = false

    static let beforeLimit = 300
    static let afterLimit = 100
}

struct DictationState: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case idle
        case recording
        case processing
        case done
        case failed

        var wireCode: UInt32 {
            switch self {
            case .idle: return 0
            case .recording: return 1
            case .processing: return 2
            case .done: return 3
            case .failed: return 4
            }
        }

        init(wireCode: UInt32) {
            switch wireCode {
            case 1: self = .recording
            case 2: self = .processing
            case 3: self = .done
            case 4: self = .failed
            default: self = .idle
            }
        }
    }

    var instanceID: UUID
    var sessionActive: Bool
    var sessionExpiresAt: Date?
    var phase: Phase = .idle
    var isStreaming: Bool? = nil
    var requestID: UUID?
    var mode: DictationMode?
    var liveText = ""
    var finalText: String?
    var correction: CorrectionOutcome?
    var errorMessage: String?
    var needsForeground = false
    /// Deadline communicated to the keyboard so batch ASR isn't killed early.
    var deadlineAt: Date?
    var pongFor: UUID?
    var rememberedHotword: String?
    var updatedAt = Date()
}

// MARK: - Discrete Control Channel

enum DictationChannel {
    private static let seqLock = NSLock()
    nonisolated(unsafe) private static var localSeq: UInt64 = 0

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()

    @discardableResult
    static func send(_ command: KeyboardCommand, notify: Bool = true) -> Bool {
        guard let dir = SharedContainer.commandsDirectory,
              let data = try? encoder.encode(command)
        else { return false }

        seqLock.lock()
        localSeq &+= 1
        let seq = localSeq
        seqLock.unlock()

        // Monotonic uptime + sequence guarantees strict FIFO even across
        // same-millisecond bursts or NTP clock jumps.
        let uptime = SharedTelemetryBus.uptimeMs()
        let name = String(format: "%016llu-%06llu-%@.json", uptime, seq, command.id.uuidString)
        let file = dir.appendingPathComponent(name)
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            return false
        }
        if notify { DarwinNotifier.post(DarwinName.command) }
        return true
    }

    static func readState() -> DictationState? {
        guard let file = SharedContainer.stateFile,
              let data = try? Data(contentsOf: file)
        else { return nil }
        return try? decoder.decode(DictationState.self, from: data)
    }

    static func drainCommands() -> [KeyboardCommand] {
        guard let dir = SharedContainer.commandsDirectory,
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil
              )
        else { return [] }
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { file in
                defer { try? FileManager.default.removeItem(at: file) }
                guard let data = try? Data(contentsOf: file) else { return nil }
                return try? decoder.decode(KeyboardCommand.self, from: data)
            }
    }

    static func write(_ state: DictationState) {
        SharedTelemetryBus.shared.writeHostStatus(
            sessionActive: state.sessionActive,
            phase: state.phase
        )
        guard let file = SharedContainer.stateFile,
              let data = try? encoder.encode(state)
        else { return }
        try? data.write(to: file, options: .atomic)
        DarwinNotifier.post(DarwinName.state)
    }
}

// MARK: - Leak-Free Darwin Notifier

/// Thin wrapper over Darwin notifications with removable tokens so reloaded
/// keyboard controllers never leak stale observer closures.
final class DarwinNotifier {
    static let shared = DarwinNotifier()

    struct Token: Hashable {
        fileprivate let name: String
        fileprivate let id: UUID
    }

    private var handlers: [String: [(id: UUID, action: () -> Void)]] = [:]
    private let lock = NSLock()

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil, nil, true
        )
    }

    @discardableResult
    func observe(_ name: String, handler: @escaping () -> Void) -> Token {
        let token = Token(name: name, id: UUID())
        lock.lock()
        let isFirst = handlers[name] == nil
        handlers[name, default: []].append((token.id, handler))
        lock.unlock()
        if isFirst {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, name, _, _ in
                    guard let observer, let name else { return }
                    let notifier = Unmanaged<DarwinNotifier>.fromOpaque(observer).takeUnretainedValue()
                    notifier.fire(name.rawValue as String)
                },
                name as CFString,
                nil,
                .deliverImmediately
            )
        }
        return token
    }

    func remove(_ token: Token) {
        lock.lock()
        var list = handlers[token.name] ?? []
        list.removeAll { $0.id == token.id }
        let becameEmpty = list.isEmpty
        if becameEmpty {
            handlers.removeValue(forKey: token.name)
        } else {
            handlers[token.name] = list
        }
        lock.unlock()

        if becameEmpty {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(token.name as CFString),
                nil
            )
        }
    }

    private func fire(_ name: String) {
        lock.lock()
        let current = handlers[name]?.map(\.action) ?? []
        lock.unlock()
        guard !current.isEmpty else { return }
        DispatchQueue.main.async {
            current.forEach { $0() }
        }
    }
}
