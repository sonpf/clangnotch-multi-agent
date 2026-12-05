import Darwin
import Foundation

@main
struct NotchDecisionLogChecks {
    static func main() throws {
        let id = "ABCDEF12-3456-4789-ABCD-1234567890AB"
        let epoch = Date(timeIntervalSince1970: 0)
        let format = NotchDecisionLog.format("revive_question", fields: [
            ("id", id),
            ("source", "agy"),
            ("state", "closed"),
            ("decision", "revive"),
            ("reason", "question"),
            ("question", "비밀 질문 \nanswered"),
            ("path", "/Users/someone/secret"),
        ], at: epoch)
        precondition(format == "1970-01-01T00:00:00.000Z revive_question id=abcdef12 source=agy state=closed decision=revive reason=question\n")
        let poisoned = NotchDecisionLog.format("completed_turn", fields: [
            ("id", "call_private\nextra"), ("source", "codex\tsecret"),
            ("state\n", "open"), ("decision", "show"), ("reason", "user's answer")
        ], at: epoch)
        precondition(poisoned == "1970-01-01T00:00:00.000Z completed_turn decision=show\n")
        precondition(NotchDecisionLog.format("arbitrary user text", at: epoch) == nil)
        let distinctRequests = [
            ("toolu_01H4uPCEGdM52Z8BF7Z217vJ", "toolu_01H4uPCEGdM52Z8BF7Z29QRG"),
            ("srvtoolu_01RjgGKdg4wLZn7897rW6YZx", "srvtoolu_01RjgGKdg4wLZn7897rW8Cha"),
            ("call_aBCDEFrTzH12345678", "call_aBCDEFrTzH87654321"),
        ]
        var collisions: [String] = []
        for (first, second) in distinctRequests {
            let a = NotchDecisionLog.shortID(first)
            let b = NotchDecisionLog.shortID(second)
            if let a, let b, a.count <= 8, b.count <= 8, a != b { continue }
            collisions.append("\(first): \(a ?? "nil") vs \(b ?? "nil")")
        }
        if !collisions.isEmpty {
            let detail = "shortID collision: " + collisions.joined(separator: "\n") + "\n"
            FileHandle.standardError.write(Data(detail.utf8))
            Darwin.exit(1)
        }
        precondition(NotchDecisionLog.shortID("call_aBCDEF") == "aBCDEF")
        precondition(NotchDecisionLog.shortID("call_aBCDEFrTzH12345678") == "12345678")
        precondition(NotchDecisionLog.shortID("toolu_012345") == "012345")
        precondition(NotchDecisionLog.shortID("agy-ask_question") == "agy-askq")
        precondition(NotchDecisionLog.shortID("agy-arbitrary") == nil)
        precondition(NotchDecisionLog.shortID("agy-ask_question_extra") == nil)
        precondition(NotchDecisionLog.shortID("call_") == nil)
        print("shortID: Claude, server tool and Codex pairs distinguishable, Gemini literal only")
        precondition(NotchDecisionLog.shortID("/private/secret") == nil)
        precondition(NotchDecisionLog.shortID("payload") == nil)
        precondition(NotchDecisionLog.shortID("req_" + String(repeating: "x", count: 150)) == nil)
        precondition(NotchDecisionLog.trimToLineBoundary(Data("part\nfull\n".utf8), startsOnBoundary: false) == Data("full\n".utf8))
        precondition(NotchDecisionLog.trimToLineBoundary(Data("full\n".utf8), startsOnBoundary: true) == Data("full\n".utf8))
        precondition(NotchDecisionLog.trimToLineBoundary(Data("part".utf8), startsOnBoundary: false).isEmpty)

        let files = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("notch-decision-checks-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }

        let log = root.appendingPathComponent("logs/ClangNotch/decisions.log")
        let writer = NotchDecisionLog(path: log, environment: [:])
        writer.record("revive_question", fields: [("id", id), ("source", "agy"), ("decision", "revive")])
        writer.drainForTesting()
        let first = try String(contentsOf: log, encoding: .utf8)
        precondition(first.hasSuffix("revive_question id=abcdef12 source=agy decision=revive\n"))
        let attrs = try files.attributesOfItem(atPath: log.path)
        precondition(attrs[.posixPermissions] as? Int == 0o600)
        let inode = attrs[.systemFileNumber] as? UInt64

        let block = Data(String(repeating: "whole-line \(String(repeating: "x", count: 35))\n", count: 8000).utf8)
        precondition(block.count > NotchDecisionLog.limit)
        try block.write(to: log)
        writer.record("permission_queue", fields: [("source", "claude"), ("decision", "show")])
        writer.drainForTesting()
        let rotated = try Data(contentsOf: log)
        precondition(rotated.count <= NotchDecisionLog.keep)
        precondition(rotated.starts(with: Data("whole-line ".utf8)))
        precondition(String(decoding: rotated, as: UTF8.self).hasSuffix("permission_queue source=claude decision=show\n"))
        let newAttrs = try files.attributesOfItem(atPath: log.path)
        precondition(newAttrs[.posixPermissions] as? Int == 0o600 && newAttrs[.systemFileNumber] as? UInt64 != inode)
        let leftovers = try files.contentsOfDirectory(atPath: log.deletingLastPathComponent().path)
        precondition(leftovers == ["decisions.log"])

        // No newline in the old file: the new record still survives rotation as one complete line.
        try Data(repeating: 120, count: NotchDecisionLog.limit + 20).write(to: log)
        writer.record("pending_done", fields: [("decision", "discard"), ("reason", "expired")])
        writer.drainForTesting()
        let last = try String(contentsOf: log, encoding: .utf8)
        precondition(last.hasSuffix("pending_done decision=discard reason=expired\n") && last.split(separator: "\n").count == 1)

        let disabledPath = root.appendingPathComponent("disabled/decisions.log")
        let disabled = NotchDecisionLog(path: disabledPath, environment: ["CLANGNOTCH_DECISION_LOG_DISABLE": "1"])
        disabled.record("completed_turn")
        disabled.drainForTesting()
        precondition(!files.fileExists(atPath: disabledPath.deletingLastPathComponent().path))

        let target = root.appendingPathComponent("protected.txt")
        try Data("unchanged".utf8).write(to: target)
        let link = root.appendingPathComponent("link.log")
        try files.createSymbolicLink(at: link, withDestinationURL: target)
        let linked = NotchDecisionLog(path: link, environment: [:])
        linked.record("completed_turn")
        linked.drainForTesting()
        let protected = try String(contentsOf: target, encoding: .utf8)
        precondition(protected == "unchanged")
        let linkAttrs = try files.attributesOfItem(atPath: link.path)
        precondition(linkAttrs[.type] as? FileAttributeType == .typeSymbolicLink)

        let redirected = root.appendingPathComponent("redirected")
        let external = root.appendingPathComponent("outside")
        try files.createDirectory(at: external, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: redirected, withDestinationURL: external)
        let throughDirectory = NotchDecisionLog(path: redirected.appendingPathComponent("decisions.log"), environment: [:])
        throughDirectory.record("completed_turn")
        throughDirectory.drainForTesting()
        precondition(!files.fileExists(atPath: external.appendingPathComponent("decisions.log").path))

        let fifo = root.appendingPathComponent("fifo.log")
        precondition(mkfifo(fifo.path, 0o600) == 0)
        let pipeLogger = NotchDecisionLog(path: fifo, environment: [:])
        pipeLogger.record("completed_turn")
        pipeLogger.drainForTesting()
        var fifoStat = stat()
        precondition(lstat(fifo.path, &fifoStat) == 0 && (fifoStat.st_mode & S_IFMT) == S_IFIFO)

        let blocked = NotchDecisionLog(path: target.appendingPathComponent("decisions.log"), environment: [:])
        blocked.record("completed_turn")
        blocked.drainForTesting()
        let afterError = try String(contentsOf: target, encoding: .utf8)
        precondition(afterError == "unchanged")
        print("notch decision log: formatting, privacy, bounded atomic rotation, disable, no-follow, FIFO and errors OK")
    }
}
