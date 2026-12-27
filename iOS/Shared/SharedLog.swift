import Darwin
import Foundation
import os

/// Cross-process diagnostics log stored in the App Group container.
/// Uses POSIX `O_APPEND` writes (atomic across processes for <4 KB lines on APFS)
/// and formats timestamps strictly on the serial utility queue (zero `DateFormatter`
/// thread-safety hazards).
enum SharedLog {
    private static let queue = DispatchQueue(label: "com.type4me.sharedlog", qos: .utility)
    private static let rotateBytes: Int64 = 512 * 1024
    private static let logger = Logger(subsystem: "com.type4me.ios", category: "SharedLog")

    static let process = Bundle.main.bundleIdentifier?.hasSuffix(".keyboard") == true ? "keyboard" : "app"

    private static let fileURL: URL? = SharedContainer.libraryDirectory?.appendingPathComponent("diagnostics.log")
    private static let oldFileURL: URL? = SharedContainer.libraryDirectory?.appendingPathComponent("diagnostics.old.log")

    static func add(_ text: String) {
        let now = Date()
        logger.debug("[\(process, privacy: .public)] \(text, privacy: .public)")
        queue.async {
            append(formatLine(now: now, text: text))
        }
    }

    /// Reads both rotated and current log files off the caller's thread.
    static func readAllAsync() async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                let parts = [oldFileURL, fileURL].compactMap { url -> String? in
                    guard let url, let data = try? Data(contentsOf: url) else { return nil }
                    return String(decoding: data, as: UTF8.self)
                }
                continuation.resume(returning: parts.joined())
            }
        }
    }

    static func clear() {
        queue.async {
            [fileURL, oldFileURL].compactMap { $0 }.forEach { try? FileManager.default.removeItem(at: $0) }
        }
    }

    private static func formatLine(now: Date, text: String) -> Data {
        var tv = timeval()
        let interval = now.timeIntervalSince1970
        tv.tv_sec = Int(interval)
        let ms = Int((interval - floor(interval)) * 1000)
        var tmVal = tm()
        var sec = tv.tv_sec
        localtime_r(&sec, &tmVal)
        let stamp = String(
            format: "%02d-%02d %02d:%02d:%02d.%03d",
            tmVal.tm_mon + 1, tmVal.tm_mday, tmVal.tm_hour, tmVal.tm_min, tmVal.tm_sec, ms
        )
        return Data("\(stamp) [\(process)] \(text)\n".utf8)
    }

    private static func append(_ line: Data) {
        guard let path = fileURL?.path else { return }
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }

        line.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = write(fd, base, raw.count)
        }

        var st = stat()
        if fstat(fd, &st) == 0, st.st_size > rotateBytes, let fileURL, let oldFileURL {
            try? FileManager.default.removeItem(at: oldFileURL)
            try? FileManager.default.moveItem(at: fileURL, to: oldFileURL)
        }
    }

    // MARK: Memory Telemetry

    static var footprintMB: Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(info.phys_footprint) / 1_048_576
    }

    static var availableMB: Double {
        Double(os_proc_available_memory()) / 1_048_576
    }

    static var memorySummary: String {
        let used = footprintMB.map { String(format: "%.1f MB", $0) } ?? "?"
        let left = String(format: "%.1f MB", availableMB)
        return L("内存 \(used)，剩余 \(left)", "memory \(used), \(left) left")
    }
}
