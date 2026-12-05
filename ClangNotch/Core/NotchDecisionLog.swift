import Darwin
import Foundation

/// Release diagnostics. Only fixed decision metadata reaches the background writer.
final class NotchDecisionLog {
    enum Event: String {
        case reviveAfterClose = "revive_after_close"
        case reviveQuestion = "revive_question"
        case completedTurn = "completed_turn"
        case pendingDone = "pending_done"
        case dismissDone = "dismiss_done"
        case permissionQueue = "permission_queue"
        case putAwayQuestion = "put_away_question"
        case openSessionFromPanel = "open_session_from_panel"
        case claudeRequests = "claude_requests"
        case codexRequests = "codex_requests"
    }

    enum Decision: String {
        case show, deferDisplay = "defer", skip, revive, clear, discard, flash, keep, exclude, putAway = "put_away"
        case foldPeek = "fold_peek", restorePeek = "restore_peek", resumeClosed = "resume_closed"
    }

    enum Reason: String {
        case permission, question, speed, tether, done, expired, fresh, frontmost, delivered, replacement
        case notClosed = "not_closed", panelOpen = "panel_open", noCandidate = "no_candidate"
        case wrapUp = "wrap_up", claudeArrival = "claude_arrival", codexArrival = "codex_arrival"
        case noClaudeArrival = "no_claude_arrival", noCodexArrival = "no_codex_arrival"
        case candidate, userClose = "user_close", panelNavigation = "panel_navigation", queueEmpty = "queue_empty"
    }

    enum Source: String { case claude, codex, agy }
    enum State: String { case closed, peeking, open }

    static let limit = 256 * 1024
    static let keep = 128 * 1024
    static let shared = NotchDecisionLog()

    private let path: URL
    private let disabled: Bool
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.decisions", qos: .utility)
    private let slots = DispatchSemaphore(value: 64)
    private lazy var formatter = Self.makeFormatter()  // accessed only on queue

    init(path: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ClangNotch/decisions.log"),
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.path = path
        self.disabled = environment["CLANGNOTCH_DECISION_LOG_DISABLE"] == "1"
    }

    /// The caller never waits for storage. A full buffer drops records while the writer catches up.
    func record(_ event: String, fields: [(String, String)] = []) {
        guard !disabled, let event = Event(rawValue: Self.token(event)),
              slots.wait(timeout: .now()) == .success else { return }
        let metadata = Self.metadata(fields)
        let timestamp = Date()
        queue.async { [self] in
            defer { slots.signal() }
            append(Data(Self.line(timestamp: formatter.string(from: timestamp), event: event, fields: metadata).utf8))
        }
    }

    /// For stand-alone checks. App call sites only use record().
    func drainForTesting() { queue.sync {} }

    static func format(_ event: String, fields: [(String, String)] = [], at: Date) -> String? {
        guard let event = Event(rawValue: token(event)) else { return nil }
        return line(timestamp: makeFormatter().string(from: at), event: event, fields: metadata(fields))
    }

    private static func makeFormatter() -> ISO8601DateFormatter {
        let result = ISO8601DateFormatter()
        result.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return result
    }

    private static func line(timestamp: String, event: Event, fields: [(String, String)]) -> String {
        ([timestamp, event.rawValue] + fields.map { "\($0.0)=\($0.1)" }).joined(separator: " ") + "\n"
    }

    private static func token(_ text: String) -> String {
        String(decoding: text.utf8.prefix(64).map { byte in
            isIDByte(byte) ? byte : 95  // replace spaces, control bytes and separators
        }, as: UTF8.self)
    }

    private static func isIDByte(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            || byte == 95 || byte == 45
    }

    /// IDs come from the known request namespaces, not arbitrary text or paths.
    static func shortID(_ id: String) -> String? {
        let bytes = id.utf8.prefix(129)
        guard bytes.count <= 128, bytes.allSatisfy(isIDByte) else { return nil }
        if UUID(uuidString: id) != nil { return String(id.prefix(8)).lowercased() }
        if id == "agy-ask_question" { return "agy-askq" }
        let prefixes = ["toolu_", "toolu-", "call_", "call-", "item_", "srvtoolu_", "req_"]
        guard let prefix = prefixes.first(where: { id.hasPrefix($0) && bytes.count > $0.utf8.count }) else { return nil }
        // These prefixes (and sometimes version digits) are shared by many requests.
        return String(id.dropFirst(prefix.count).suffix(8))
    }

    private static func metadata(_ fields: [(String, String)]) -> [(String, String)] {
        var safe: [String: String] = [:]
        for (key, value) in fields.prefix(8) {
            switch token(key) {
            case "id": safe["id"] = shortID(value)
            case "source": safe["source"] = Source(rawValue: token(value))?.rawValue
            case "state": safe["state"] = State(rawValue: token(value))?.rawValue
            case "decision": safe["decision"] = Decision(rawValue: token(value))?.rawValue
            case "reason": safe["reason"] = Reason(rawValue: token(value))?.rawValue
            default: continue
            }
        }
        return ["id", "source", "state", "decision", "reason"].compactMap { key in safe[key].map { (key, $0) } }
    }

    /// A truncated tail starts in the middle of a line unless it follows an existing newline.
    static func trimToLineBoundary(_ tail: Data, startsOnBoundary: Bool) -> Data {
        if startsOnBoundary { return tail }
        guard let newline = tail.firstIndex(of: 10) else { return Data() }
        return tail.suffix(from: tail.index(after: newline))
    }

    private func append(_ record: Data) {
        let name = path.lastPathComponent
        guard path.isFileURL, !name.isEmpty, name != ".", name != ".." else { return }
        let directory = Self.openDirectory(path.deletingLastPathComponent())
        guard directory >= 0 else { return }
        defer { close(directory) }
        let fd = openat(directory, name, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &info) == 0, Self.safeFile(info),
              Self.matches(directory, name, info) else { return }
        // Preserve the one-line format even if an earlier append ended partway through a record.
        if info.st_size > 0 {
            guard let last = Self.read(fd, at: info.st_size - 1, count: 1) else { return }
            if last.first != 10 && !Self.write(fd, Data([10])) { return }
        }
        guard Self.write(fd, record), fstat(fd, &info) == 0, info.st_size > Self.limit else { return }
        Self.rotate(directory, name: name, file: fd, info: info)
    }

    private static func safeFile(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && (info.st_mode & 0o077) == 0
            && info.st_uid == geteuid() && info.st_nlink == 1
    }

    private static func matches(_ directory: Int32, _ name: String, _ original: stat) -> Bool {
        var current = stat()
        return fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0 && safeFile(current)
            && current.st_dev == original.st_dev && current.st_ino == original.st_ino
            && current.st_size == original.st_size
            && current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec
            && current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec
    }

    // Walk directory descriptors so neither an intermediate symlink nor a swapped directory can redirect writes.
    private static func openDirectory(_ url: URL) -> Int32 {
        let components = url.pathComponents
        guard components.first == "/" else { return -1 }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var directory = open("/", flags)
        guard directory >= 0 else { return -1 }
        for part in components.dropFirst() {
            guard part != ".", part != ".." else { close(directory); return -1 }
            var next = openat(directory, part, flags)
            if next < 0 && errno == ENOENT {
                if mkdirat(directory, part, 0o700) == 0 || errno == EEXIST {
                    next = openat(directory, part, flags)
                }
            }
            close(directory)
            guard next >= 0 else { return -1 }
            directory = next
        }
        return directory
    }

    private static func rotate(_ directory: Int32, name: String, file: Int32, info: stat) {
        let offset = info.st_size - off_t(keep)
        guard let tail = read(file, at: offset - 1, count: keep + 1) else { return }
        let kept = trimToLineBoundary(Data(tail.dropFirst()), startsOnBoundary: tail.first == 10)
        let temporary = ".decisions-" + UUID().uuidString + ".tmp"
        let replacement = openat(directory, temporary,
                                 O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard replacement >= 0 else { return }
        defer {
            close(replacement)
            _ = unlinkat(directory, temporary, 0)
        }
        guard write(replacement, kept), matches(directory, name, info) else { return }
        _ = renameat(directory, temporary, directory, name)
    }

    private static func read(_ fd: Int32, at offset: off_t, count: Int) -> Data? {
        var data = Data(count: count)
        let complete = data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let bytes = buffer.baseAddress else { return false }
            var read = 0
            while read < count {
                let n = pread(fd, bytes.advanced(by: read), count - read, offset + off_t(read))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                read += n
            }
            return true
        }
        return complete ? data : nil
    }

    private static func write(_ fd: Int32, _ data: Data) -> Bool {
        if data.isEmpty { return true }
        return data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let bytes = buffer.baseAddress else { return false }
            var written = 0
            while written < buffer.count {
                let n = Darwin.write(fd, bytes.advanced(by: written), buffer.count - written)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                written += n
            }
            return true
        }
    }
}
