import Foundation
import SQLite3

/// All provider databases are opened read-only. A missing or newer schema is
/// treated as an unknown state, never as a reason to enqueue a conversation.
final class ReadDB {
    private let db: OpaquePointer
    private let stillValid: () -> Bool
    init(_ url: URL) throws {
        var connection: OpaquePointer?
        // A closed WAL database may have no -shm file. On macOS the
        // read-only SQLite build cannot create it. Use an immutable view only
        // while the database stays unchanged and has no journal at either end.
        func fingerprint() -> String? {
            let fm = FileManager.default
            guard !["-wal", "-shm", "-journal"].contains(where: { fm.fileExists(atPath: url.path + $0) }),
                  let attributes = try? fm.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date,
                  let inode = attributes[.systemFileNumber], let size = attributes[.size] else { return nil }
            return "\(inode)-\(modified.timeIntervalSince1970)-\(size)"
        }
        var flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        var name = url.path
        if let snapshot = fingerprint() {
            name = url.absoluteString + "?immutable=1&mode=ro"
            flags |= SQLITE_OPEN_URI
            stillValid = { fingerprint() == snapshot }
        } else {
            stillValid = { true }
        }
        let rc = sqlite3_open_v2(name, &connection, flags, nil)
        guard rc == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw RelayError(Message("error.file", ["file":.literal(url.lastPathComponent)]))
        }
        db = connection
        sqlite3_busy_timeout(db, 800)
    }
    deinit { sqlite3_close(db) }
    struct Row {
        var stmt: OpaquePointer
        func str(_ col: Int32) -> String {
            guard let p = sqlite3_column_text(stmt, col) else { return "" }
            return String(cString: p)
        }
        func n(_ col: Int32) -> Int64 { sqlite3_column_int64(stmt, col) }
        func bytesAsText(_ col: Int32) -> String {
            guard let p = sqlite3_column_blob(stmt, col) else { return "" }
            let n = min(Int(sqlite3_column_bytes(stmt, col)), 131072)
            return String(decoding: UnsafeRawBufferPointer(start: p, count: n), as: UTF8.self)
        }
    }
    func rows<T>(_ sql: String, _ args: [String] = [], _ transform: (Row) throws -> T) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw RelayError("error.index")
        }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in args.enumerated() {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(stmt, Int32(i + 1), value, -1, transient) == SQLITE_OK else { throw RelayError("error.invalidID") }
        }
        var result = [T]()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: result.append(try transform(Row(stmt: stmt)))
            case SQLITE_DONE:
                guard stillValid() else { throw RelayError("error.recent") }
                return result
            default: throw RelayError("error.updating")
            }
        }
    }
}

enum Classification {
    static func codex(status: String, error: JSON?) -> Phase {
        switch status {
        case "completed": return .complete
        case "interrupted", "cancelled", "canceled": return .stopped
        case "inProgress", "in_progress": return .active
        case "failed":
            // final_agent_item_id may point to a progress update or an
            // answered question sent hours before the terminal error.
            if error?["codexErrorInfo"] as? String == "usageLimitExceeded" { return .quota }
            return .failed
        default: return .unknown
        }
    }
    static func googleError(_ detail: String) -> Phase {
        let s = detail.lowercased()
        // Never decide based on a user prompt, assistant response or a tool's stdout.
        let blocked = ["permission denied", "unauthenticated", "cancelled", "canceled", "billing",
                       "payment required", "budget exceeded", "user aborted", "取消", "请登录"]
        if blocked.contains(where: s.contains) { return .failed }
        let phrases = ["quota exhausted", "quota_exhausted", "quota has been exhausted",
                       "quota exceeded", "quota_exceeded", "exceeded your quota", "exhausted your quota",
                       "exhausted the quota", "model quota limit", "model quota reached", "quota has been reached",
                       "usage limit reached", "hit your usage limit", "reached your usage limit", "usage_limit_exceeded",
                       "已达到用量上限", "额度用尽", "已用完额度", "配额已耗尽", "已达到配额上限", "超出配额"]
        let limit = ["quota", "usage limit", "rate limit", "resource_exhausted", "resource exhausted", "用量", "额度", "配额"].contains(where: s.contains)
        let reset = ["try again at", "quota will reset", "quota resets", "available again", "5-hour limit", "five hour limit", "额度刷新"].contains(where: s.contains)
        return (phrases.contains(where: s.contains) || (limit && reset)) ? .quota : .failed
    }
}

struct Scanner {
    var paths: Paths
    var providers: ProviderRegistry = .builtIn

    func load() -> Inventory {
        var result = Inventory()
        for provider in providers.resumes {
            result.blockers[provider.id] = provider.blocker(paths: paths)
            do { result.sessions += try sessions(provider.id) }
            catch { result.issues[provider.id] = (error as? RelayError)?.message ?? .literal(error.localizedDescription) }
        }
        result.sessions.sort { $0.time > $1.time }
        result.lastRead = Date()
        return result
    }
    func single(_ session: Session) throws -> Session {
        guard let current = try sessions(session.host, only: session.uuid).first else { throw RelayError("error.archived") }
        return current
    }
    func sessions(_ host: Host, only: String? = nil) throws -> [Session] {
        guard let provider = providers.resume(for: host) else { throw RelayError("gate.unreadable") }
        let rows = try provider.sessions(paths: paths, only: only)
        // A provider must never supply another channel's sessions or an
        // ambiguous match during the last check before a handoff. Slashes
        // separate the host, session and revision in persisted receipt keys.
        var seen = Set<String>()
        for row in rows {
            guard row.host == host, !row.uuid.isEmpty, !row.uuid.contains("/"), only == nil || row.uuid == only,
                  seen.insert(row.uuid).inserted else { throw RelayError("error.invalidID") }
        }
        return rows
    }
}

enum LocalSessions {
    static func codex(paths: Paths, only: String?) throws -> [Session] {
        if let only, UUID(uuidString: only) == nil { return [] }
        let base = paths.data(.codex)
        guard FileManager.default.fileExists(atPath: base.path) else { return [] }
        let fm = FileManager.default
        let index = try ReadDB(base.appendingPathComponent("state_5.sqlite"))
        let history = try ReadDB(base.appendingPathComponent("thread_history_1.sqlite"))
        func optional(_ name: String) throws -> ReadDB? {
            let url = base.appendingPathComponent(name)
            return try fm.fileExists(atPath: url.path) ? ReadDB(url) : nil
        }
        let goals = try optional("goals_1.sqlite")
        let queue = try optional("queue_1.sqlite")
        let predicate = only == nil ? "" : " AND id = ?"
        let sql = """
            SELECT id, substr(coalesce(nullif(name,''),title),1,100), cwd, updated_at, creator_account_id, model
            FROM threads WHERE archived=0 AND model_provider='openai' AND attached_thread_parent_id IS NULL
              AND source IN ('vscode','cli','exec','appServer','app_server')
              AND coalesce(thread_source,'user') IN ('user','') \(predicate)
            ORDER BY updated_at DESC
            """
        let all = try index.rows(sql, only.map { [$0] } ?? []) { r -> Session? in
            let id = r.str(0)
            guard UUID(uuidString: id) != nil else { return nil }
            let turnSQL = """
                SELECT turn_id, status, error_json, started_at, completed_at
                FROM thread_turns WHERE thread_id=? ORDER BY rollout_ordinal DESC LIMIT 1
                """
            return try history.rows(turnSQL, [id]) { t -> Session in
                let err = (try? JSONSerialization.jsonObject(with: Data(t.str(2).utf8))) as? JSON
                let reason = err?["message"] as? String ?? ""
                var phase = Classification.codex(status: t.str(1), error: err)
                let when = t.n(4) > 0 ? t.n(4) : r.n(3)
                if phase == .quota && t.n(4) == 0 { phase = .unknown }
                if phase == .quota || phase == .active {
                    let goal = try goals?.rows("SELECT status FROM thread_goals WHERE thread_id=?", [id]) { $0.str(0) }.first
                    let queued = try queue?.rows("SELECT 1 FROM queued_items WHERE thread_id=? LIMIT 1", [id]) { $0.n(0) }.first
                    if queued != nil { phase = .waiting }
                    if ["paused", "blocked", "budget_limited"].contains(goal ?? "") { phase = .waiting }
                    if goal == "complete" { phase = .complete }
                }
                let time = Date(timeIntervalSince1970: TimeInterval(when))
                return Session(host: .codex, uuid: id, title: r.str(1), folder: r.str(2), time: time,
                               phase: phase, revision: t.str(0), input: t.str(0),
                               retryAt: phase == .quota ? TimeTools.retry(reason, from: time) : nil,
                               account: r.str(4).isEmpty ? nil : r.str(4), model: r.str(5))
            }.first
        }
        return all.compactMap { $0 }
    }
    static func google(_ host: Host, base: URL, only: String?) throws -> [Session] {
        if let only, UUID(uuidString: only) == nil { return [] }
        let indexURL = base.appendingPathComponent("conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return [] }
        let index = try ReadDB(indexURL)
        let columns = try index.rows("PRAGMA table_info(conversation_summaries)") { $0.str(1) }
        let waiting = columns.contains("has_waiting_steps") ? "has_waiting_steps" : "0"
        let top = columns.contains("non_top_level") ? " AND non_top_level=0" : ""
        let predicate = only == nil ? "" : " AND conversation_id=?"
        let sql = """
            SELECT conversation_id, substr(title,1,100), workspace_uris, last_modified_time, status,
              not_fully_idle,killed,last_user_input_step_index,step_count,\(waiting)
            FROM conversation_summaries WHERE parent_conversation_id='' AND nesting_depth=0
              AND battle_id='' \(top) \(predicate) ORDER BY last_modified_time DESC
            """
        let archivedIDs = Set(try index.rows("SELECT DISTINCT conversation_id FROM conversations_fts WHERE CAST(archived AS INTEGER) != 0") { $0.str(0) })
        let all = try index.rows(sql, only.map { [$0] } ?? []) { r -> Session? in
            let id = r.str(0)
            guard UUID(uuidString: id) != nil, !archivedIDs.contains(id), r.n(7) >= 0,
                  let time = TimeTools.parse(r.str(3)) else { return nil }
            let workspace = Self.workspace(r.str(2))
            var s = Session(host: host, uuid: id, title: r.str(1), folder: workspace, time: time, phase: .unknown,
                            revision: "\(r.n(7))-\(r.n(8))", input: "\(r.n(7))")
            let status = r.str(4)
            if r.n(6) != 0 || status.contains("CANCEL") { s.phase = .stopped; return s }
            if r.n(9) != 0 { s.phase = .waiting; return s }
            if r.n(5) != 0 || ["CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_BUSY"].contains(status) {
                s.phase = .active
                return s
            }
            guard status == "CASCADE_RUN_STATUS_IDLE" else { return s }
            let file = base.appendingPathComponent("conversations/\(id).db")
            guard let db = try? ReadDB(file) else { return s }
            let stepSQL = """
                SELECT idx,step_type,status,error_details,CASE WHEN step_type=17 THEN step_payload END,step_format
                FROM steps ORDER BY idx DESC LIMIT 1
                """
            let latest = try? db.rows(stepSQL) { t -> Session in
                // The summary and timeline must agree, including while a WAL is being flushed.
                guard t.n(0) + 1 == r.n(8), t.n(0) > r.n(7), t.n(5) == 0 else { return s }
                let kind = t.n(1)
                let detail = t.bytesAsText(3) + "\n" + t.bytesAsText(4)
                if kind == 17 || (kind == 15 && !t.bytesAsText(3).isEmpty && t.n(2) != 3) {
                    s.phase = Classification.googleError(detail)
                    let lower = detail.lowercased()
                    if s.phase == .quota {
                        s.retryAt = TimeTools.retry(detail, from: time)
                        if lower.contains("gemini") && !lower.contains("claude") { s.model = "gemini" }
                        if lower.contains("claude") && !lower.contains("gemini") { s.model = "claude" }
                    } else {
                        s.manualEligible = kind == 17 && !["permission", "cancel", "billing", "aborted", "budget", "unauthenticated", "取消", "拒绝"].contains(where: lower.contains)
                    }
                } else if (kind == 2 || kind == 15) && t.n(2) == 3 {
                    s.phase = .complete
                }
                return s
            }.first
            return latest ?? s
        }
        return all.compactMap { $0 }
    }
    static func workspace(_ raw: String) -> String {
        let list = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String]
        let first = list?.first ?? raw.components(separatedBy: ",").first ?? ""
        if first.hasPrefix("file://"), let url = URL(string: first), url.isFileURL, (url.host ?? "").isEmpty { return url.path }
        return first.hasPrefix("/") ? first : ""
    }
}
