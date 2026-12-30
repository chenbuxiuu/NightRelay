import AppKit
import Foundation

/// Use the desktop's writer, never thread/resume or turn/start on this route.
/// The short-lived stdio client submits one queue entry without taking ownership.
struct DesktopCodex {
    let paths: Paths
    var owns: (@Sendable (String) -> Bool)? = nil
    var openChat: (@Sendable (String) throws -> Void)? = nil
    var timeout: TimeInterval = 25

    static func link(_ id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return URL(string: "codex://threads/" + id)
    }
    private func loaded(_ id: String) -> Bool {
        if let owns { return owns(id) }
        guard paths.programs == nil, UUID(uuidString: id) != nil else { return false }
        let file = paths.data(.codex).appendingPathComponent("thread-writer-locks/\(id).lock")
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        let appIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").map(\.processIdentifier))
        guard !appIDs.isEmpty else { return false }
        // Only query ownership and parent PIDs. No command lines, no private sockets.
        func process(_ args: [String]) -> (Int32,Int32)? {
            guard let p = try? Child(URL(fileURLWithPath: "/usr/sbin/lsof"), ["-nPR", "-FpR"] + args, at: paths.home),
                  let (status, bytes) = try? p.collect(timeout: 3), status == 0 else { return nil }
            let lines = String(decoding: bytes, as: UTF8.self).split(separator: "\n")
            let pids = lines.filter { $0.first == "p" }
            guard pids.count == 1, let pid = Int32(pids[0].dropFirst()),
                  let parent = lines.first(where: { $0.first == "R" }), let ppid = Int32(parent.dropFirst()) else { return nil }
            return (pid, ppid)
        }
        guard var pair = process([file.path]) else { return false }
        for _ in 0..<4 {
            if appIDs.contains(pair.0) || appIDs.contains(pair.1) { return true }
            guard pair.1 > 1, pair.1 != getpid(), let parent = process(["-a","-p",String(pair.1),"-d","txt"]) else { return false }
            pair = parent
        }
        return false
    }
    func isLoaded(_ id: String) -> Bool { loaded(id) }
    private func open(_ id: String) throws {
        if let openChat { try openChat(id); return }
        guard paths.programs == nil, let url = Self.link(id),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") else {
            throw RelayError("error.desktopMissing")
        }
        DispatchQueue.main.async {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
        }
    }

    func send(_ job: Job, _ rpc: CodexRPC, context: ResumeContext) throws -> Outcome {
        let s = job.session, id = s.uuid
        guard s.host == .codex, Self.link(id) != nil else { throw RelayError("error.invalidChat") }
        _ = try context.check.stillValid(job)
        if !loaded(id) {
            try open(id)
            let limit = Date().addingTimeInterval(min(20,timeout))
            while Date() < limit && !loaded(id) { Thread.sleep(forTimeInterval: 0.5) }
        }
        guard loaded(id) else { throw RelayError("error.waitingDesktop") }
        try rpc.verifyLimits(s)
        try rpc.verifyTurn(s)
        guard try rpc.queued(id).isEmpty, loaded(id) else { throw RelayError("error.queueOccupied") }
        try context.beginSubmission()
        let token = job.token.uuidString.lowercased()
        // Once add has been attempted, a missing acknowledgment cannot justify
        // a second send. Only a confirmed deletion of our own item is retryable.
        do {
            let reply = try rpc.request("thread/queue/add", ["threadId":id, "clientUserMessageId":token,
                                                             "input":[["type":"text","text":continuationPrompt]]])
            guard let item = reply["queuedSubmission"] as? JSON,
                  let queueID = item["id"] as? String, !queueID.isEmpty,
                  item["clientUserMessageId"] as? String == token else {
                return .uncertain("error.queueReceipt")
            }
            let deadline = Date().addingTimeInterval(timeout)
            repeat {
                if try delivered(id, token) { return .desktopStarted }
                guard Store(paths:paths).permits(event:s.event,token:job.token),
                      let current = try? Scanner(paths: paths, providers: context.check.providers).single(s),
                      current.revision == s.revision, current.phase == .waiting || current.phase == .quota else { break }
                if Date() >= deadline { break }
                Thread.sleep(forTimeInterval: 0.5)
            } while true
            if try delivered(id, token) { return .desktopStarted }
            if let entry = try rpc.queued(id).first(where: { $0["id"] as? String == queueID }),
               entry["clientUserMessageId"] as? String == token,
               let content = entry["input"] as? [JSON], content.count == 1,
               content[0]["text"] as? String == continuationPrompt {
                let deletion = try rpc.request("thread/queue/delete", ["threadId":id,"queuedSubmissionId":queueID])
                if deletion["deleted"] as? Bool == true { return .notSent("error.withdrawn") }
            }
            // Allow the desktop's history projection to catch up with dequeue.
            for _ in 0..<6 {
                if try delivered(id, token) { return .desktopStarted }
                Thread.sleep(forTimeInterval: 0.5)
            }
            return .uncertain("error.noHistory")
        } catch {
            if (try? delivered(id,token)) == true { return .desktopStarted }
            return .uncertain("error.unknownQueue")
        }
    }
    private func delivered(_ id: String, _ token: String) throws -> Bool {
        let history = try ReadDB(paths.data(.codex).appendingPathComponent("thread_history_1.sqlite"))
        let match = try history.rows("""
            SELECT 1 FROM thread_items WHERE thread_id=? AND item_type='userMessage'
              AND (lower(json_extract(item_json,'$.clientId'))=? OR lower(item_id)=?)
              LIMIT 1
            """, [id,token,token]) { $0.n(0) }
        return !match.isEmpty
    }
}
