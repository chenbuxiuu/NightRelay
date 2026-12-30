import Foundation
import SQLite3
import Darwin
import os

private func sql(_ file: URL, _ statements: String) throws {
    var db: OpaquePointer?
    guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw TestFailure.failed("open fixture") }
    defer { sqlite3_close(db) }
    guard sqlite3_exec(db, statements, nil, nil, nil) == SQLITE_OK else { throw TestFailure.failed(String(cString:sqlite3_errmsg(db))) }
}

// The test executable acts as either CLI, using the actual JSON transports.
// No request may escape the test directory.
private func emit(_ obj: JSON) {
    var bytes = try! JSONSerialization.data(withJSONObject:obj)
    bytes.append(10)
    try! FileHandle.standardOutput.write(contentsOf:bytes)
}
private func simulate(_ args:[String]) {
    let suite = Suite()
    if args.first == "app-server" {
        var desktop = false
        let mockQueue = URL(fileURLWithPath: "queued.json")
        func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: name) }
        while let line = readLine() {
            let request = try! JSONSerialization.jsonObject(with:Data(line.utf8)) as! JSON
            guard let id = request["id"] as? Int else { continue }
            let method = request["method"] as! String
            let p = request["params"] as? JSON
            var response: JSON = [:]
            switch method {
            case "initialize":
                desktop = (p?["capabilities"] as? JSON)?["experimentalApi"] as? Bool == true
                response = ["userAgent":"fixture"]
            case "account/rateLimits/read": response = ["accountId":"sample","rateLimits":["primary":["usedPercent":5,"windowDurationMins":300]]]
            case "thread/turns/list":
                let done = FileManager.default.fileExists(atPath:"changed")
                response = ["data":[["id":suite.turn, "status":done ? "completed" : "failed",
                                     "error":["codexErrorInfo":"usageLimitExceeded"]] as JSON]]
            case "thread/queue/list":
                guard desktop, p?["threadId"] as? String == suite.thread else { exit(7) }
                var items: [JSON] = []
                if has("queued.json") {
                    items.append(try! JSONSerialization.jsonObject(with: Data(contentsOf: mockQueue)) as! JSON)
                }
                if has("user-pending") { items.append(["id": "user-owned"]) }
                response = ["data": items]
            case "thread/queue/add":
                guard desktop, p?["threadId"] as? String == suite.thread,
                      let token = p?["clientUserMessageId"] as? String, UUID(uuidString: token) != nil,
                      let input = p?["input"] as? [JSON], input.count == 1,
                      input[0]["text"] as? String == continuationPrompt,
                      !has("queued.json"), !has("user-pending"), !has("changed") else { exit(8) }
                var entry: JSON = ["id": "queue-1", "clientUserMessageId": token, "input": input]
                response = ["queuedSubmission": entry]
                if has("hold") {
                    if has("edited") { entry["input"] = [["type":"text","text":"User edit"]] }
                    try! JSONSerialization.data(withJSONObject:entry).write(to:mockQueue)
                } else {
                    let db = URL(fileURLWithPath: ".codex/thread_history_1.sqlite")
                    try! sql(db, """
                    INSERT INTO thread_items VALUES('\(suite.thread)','userMessage','sample','{"clientId":"\(token)"}');
                    """)
                }
            case "thread/queue/delete":
                guard desktop, p?["threadId"] as? String == suite.thread, p?["queuedSubmissionId"] as? String == "queue-1",
                      !has("edited"), has("queued.json") else { exit(9) }
                try! FileManager.default.removeItem(at:mockQueue)
                response = ["deleted":true]
            case "thread/resume":
                FileManager.default.createFile(atPath:"resume-called",contents:Data())
                guard !desktop else { exit(10) }
                guard p?["threadId"] as? String == suite.thread else { exit(2) }
                response = ["thread":["id":suite.thread,"status":["type":"idle"]] as JSON]
            case "turn/start":
                guard p?["threadId"] as? String == suite.thread,
                      (p?["input"] as? [JSON])?.first?["text"] as? String == continuationPrompt else { exit(2) }
                let path = "codex-sent"
                guard !FileManager.default.fileExists(atPath:path) else { exit(3) }
                FileManager.default.createFile(atPath:path,contents:Data())
                let fd = open("codex-write.lock", O_CREAT | O_RDWR, 0o600)
                guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { exit(6) }
                defer { close(fd) }
                emit(["id":id,"result":["turn":["id":"ack"]]])
                emit(["method":"turn/completed","params":["turn":["id":"ack","status":"completed"]]])
                // Model a server that keeps a write lock until the client
                // closes stdin, even after it reports a completed turn.
                while readLine() != nil {}
                return
            default: exit(1)
            }
            emit(["id":id,"result":response])
        }
    } else if args == ["usage", "--json"] {
        let group: JSON = ["name": "Gemini Models", "buckets": [["window": "weekly", "remaining_fraction": 0.33]]]
        emit(["status": "SUCCESS", "command": ["name": "usage", "data": ["groups": [group]]] as JSON])
    } else if args.first == "conversations" {
        print("\(suite.thread)  1.0 MB  2026-12-26 00:00  idle    example")
    } else if args.first == "--conversation" {
        guard args[1] == suite.thread, args.contains("--sandbox"), args.last == continuationPrompt else { exit(5) }
        FileManager.default.createFile(atPath:"agy-sent",contents:Data())
        emit(["event":"init","init":["conversation_id":suite.thread]])
        emit(["event":"result","result":["conversation_id":suite.thread,"status":"SUCCESS"]])
    } else { exit(4) }
}

extension Suite {
    mutating func integration() throws {
        let now = self.now
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("NightRelay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temp) }
        let exe = Bundle.main.executableURL!
        let paths = Paths(home:temp,programs:[.codex:exe,.google:exe])
        let scanner = Scanner(paths:paths)
        let store = Store(paths:paths)
        let main = paths.data(.codex)
        try FileManager.default.createDirectory(at:main,withIntermediateDirectories:true)
        let history = main.appendingPathComponent("thread_history_1.sqlite")
        let num = Int(now.timeIntervalSince1970)-80
        try sql(main.appendingPathComponent("state_5.sqlite"),"""
        CREATE TABLE threads(id TEXT,name TEXT,title TEXT,cwd TEXT,updated_at INTEGER,creator_account_id TEXT,model TEXT,archived INTEGER,
        model_provider TEXT,attached_thread_parent_id TEXT,source TEXT,thread_source TEXT);
        INSERT INTO threads VALUES('\(thread)','演示','演示','/tmp',\(num),'sample','model',0,'openai',null,'vscode','user');
        """)
        try sql(history,"""
        CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT,status TEXT,error_json TEXT,started_at INTEGER,completed_at INTEGER,
        final_agent_item_id TEXT,rollout_ordinal INTEGER);
        CREATE TABLE thread_items(thread_id TEXT,item_type TEXT,item_id TEXT,item_json TEXT);
        INSERT INTO thread_turns VALUES('\(thread)','\(turn)','failed','{"codexErrorInfo":"usageLimitExceeded"}',\(num-100),\(num),null,1);
        """)
        let s = try scanner.sessions(.codex)[0]
        try expect(s.phase == .quota, "read persisted Codex error")
        try sql(history,"UPDATE thread_turns SET final_agent_item_id='call_progress';")
        try expect(try scanner.single(s).phase == .quota, "progress sent before quota failure does not imply completion")
        let goal = main.appendingPathComponent("goals_1.sqlite")
        try sql(goal,"CREATE TABLE thread_goals(thread_id TEXT,status TEXT); INSERT INTO thread_goals VALUES('\(thread)','complete');")
        try expect(try scanner.single(s).phase == .complete, "completed goal blocks")
        try sql(goal,"UPDATE thread_goals SET status='active';")
        let queue = main.appendingPathComponent("queue_1.sqlite")
        try sql(queue,"CREATE TABLE queued_items(thread_id TEXT); INSERT INTO queued_items VALUES('\(thread)');")
        try expect(try scanner.single(s).phase == .waiting, "queued user message blocks")
        try sql(queue,"DELETE FROM queued_items;")
        let lock = try SingleInstance(paths:paths)
        try expect((try? SingleInstance(paths:paths)) == nil, "process exclusion")
        withExtendedLifetime(lock) {}
        var l = startedArray(s)
        let fromV11 = try JSONDecoder().decode(Preferences.self, from:Data("""
            {"automatic":["codex"],"stayAwake":true,"hours":24,"dailyLimit":3}
            """.utf8))
        try expect(fromV11.usesDesktop && fromV11.hours == 24 && fromV11.automatic == [.codex], "upgrade preserves watch and uses desktop")
        try expect(DesktopCodex.link(s.uuid)?.absoluteString == "codex://threads/" + s.uuid &&
                   DesktopCodex.link("new?prompt=ignore") == nil, "deep link only opens one known UUID")
        let desktopJob = l.reserve(l.watches[s.id]!,inventory:inv(s),quota:allowance(),now:now)!
        try expect(desktopJob.inApp, "original app by default")
        try store.write(l)
        var pending = s
        pending.phase = .waiting
        l.reconcile(inv(pending), now:now)
        try expect(l.watches[s.id] != nil, "scanner cannot cancel its own pending handoff")
        let state = OSAllocatedUnfairLock(initialState: (loaded: false, opened: [String]()))
        let route = DesktopCodex(paths: paths, owns: { id in state.withLock { $0.loaded && id == s.uuid } },
                                 openChat: { id in state.withLock { $0.opened.append(id) } }, timeout: 0)
        let direct = Runner(paths: paths, providers: try ProviderRegistry(
            usages: [CodexUsage()], resumes: [CodexResume(desktop: route)]))
        func attempt() -> Outcome? {
            var verdict: Outcome?
            direct.execute(desktopJob) { verdict = $0 } done: { _ in }
            return verdict
        }
        func url(_ file: String) -> URL { temp.appendingPathComponent(file) }
        func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath:url(file).path) }
        func skipped(_ outcome: Outcome?) -> Bool { if case .notSent = outcome { return true }; return false }
        try expect(skipped(attempt()) && state.withLock({ $0.opened }) == [s.uuid], "unavailable desktop opens only original, then waits")
        state.withLock { $0.loaded = true }
        for block in ["changed", "user-pending"] {
            try Data().write(to:url(block))
            try expect(skipped(attempt()) && !has("queued.json"), "desktop rechecks " + block)
            try FileManager.default.removeItem(at:url(block))
        }
        try Data().write(to:url("hold"))
        let unsent = attempt()
        try expect(skipped(unsent) && !has("queued.json"), "withdraw only our unconsumed queued item")
        var retry = l
        if let unsent { retry.finish(desktopJob,unsent,now:now) }
        try expect(retry.receipts[s.event] == nil && retry.watches[s.id]?.retryAfter != nil, "safe retry after confirmed withdrawal")
        try Data().write(to:url("edited"))
        let edited = attempt()
        var uncertain = l
        if let edited { uncertain.finish(desktopJob, edited, now:now) }
        try expect(uncertain.receipts[s.event]?.state == "uncertain" && has("queued.json"), "edited queue message spared, no duplicate")
        for file in ["hold","edited","queued.json"] { try FileManager.default.removeItem(at:url(file)) }
        let delivered = attempt()
        if case .desktopStarted = delivered { l.finish(desktopJob, .desktopStarted, now:now) }
        try expect(l.receipts[s.event]?.state == "sent" && l.watches.isEmpty && state.withLock({ $0.opened.count }) == 1,
                   "desktop consumes same conversation message")
        try expect(!has("resume-called") && !has("codex-sent"), "desktop route never requests writer lock or starts a CLI turn")
        try store.write(l)
        try expect(skipped(attempt()), "consumed desktop receipt cannot send a second time")
        l = startedArray(s)
        l.settings.codexInApp = false
        let job = l.reserve(l.watches[s.id]!,inventory:inv(s),quota:allowance(),now:now)!
        try expect(!job.inApp, "explicit opt-in for managed mode")
        try store.write(l)
        try expect(try store.read() == l, "ledger roundtrip")
        try expect(store.permits(event:s.event,token:job.token), "authorized receipt")
        try expect(!store.permits(event:s.event,token:UUID()), "other token invalid")
        let changed = temp.appendingPathComponent("changed")
        try Data().write(to:changed)
        var ran = false, result = ""
        let runner = Runner(paths:paths)
        runner.execute(job) { outcome in
            if case .notSent = outcome { result = "skipped" }
        } done: { _ in }
        try expect(result == "skipped" && !FileManager.default.fileExists(atPath:temp.appendingPathComponent("codex-sent").path),"live RPC last-second completion")
        try FileManager.default.removeItem(at:changed)
        var ownedAtStart = false
        var releasedAtEnd = false
        func canLock() -> Bool {
            let fd = open(temp.appendingPathComponent("codex-write.lock").path, O_RDWR)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            return flock(fd, LOCK_EX | LOCK_NB) == 0
        }
        runner.execute(job) { outcome in
            if case .accepted = outcome { ran = true; ownedAtStart = !canLock() }
            l.finish(job,outcome,now:now)
        } done: { problem in
            if problem != nil { ran = false }
            releasedAtEnd = canLock()
        }
        try expect(ran && FileManager.default.fileExists(atPath:temp.appendingPathComponent("codex-sent").path),"mock Codex JSON-RPC delivery")
        try expect(ownedAtStart, "exclusive write ownership during Codex execution")
        try expect(releasedAtEnd, "release writer before reporting completion to the UI")
        try store.write(l)
        try expect(!store.permits(event:s.event,token:job.token),"receipt consumed")
        try sql(history,"INSERT INTO thread_turns VALUES('\(thread)','later','completed',null,\(num),\(num+1),'reply',2);")
        try expect(try scanner.single(s).phase == .complete, "new completed turn invalidates stale quota")
        for host in [Host.desktop,.cli] {
            let base = paths.data(host == .desktop ? .desktop : .cli)
            try FileManager.default.createDirectory(at:base.appendingPathComponent("conversations"),withIntermediateDirectories:true)
            let index = base.appendingPathComponent("conversation_summaries.db")
            let file = base.appendingPathComponent("conversations/\(thread).db")
            try sql(index,"""
            CREATE TABLE conversation_summaries(conversation_id TEXT, title TEXT, workspace_uris TEXT,last_modified_time TEXT,status TEXT,
            not_fully_idle INTEGER,killed INTEGER,last_user_input_step_index INTEGER,step_count INTEGER,parent_conversation_id TEXT,
            nesting_depth INTEGER,battle_id TEXT);
            CREATE TABLE conversations_fts(conversation_id TEXT,archived INTEGER);
            INSERT INTO conversations_fts VALUES('\(thread)',0);
            INSERT INTO conversation_summaries VALUES('\(thread)','Task','\(temp.path)','\(num)','CASCADE_RUN_STATUS_IDLE',0,0,3,6,'',0,'');
            """)
            try sql(file,"""
            CREATE TABLE steps(idx INTEGER PRIMARY KEY,step_type INTEGER,status INTEGER,error_details BLOB,step_payload BLOB,step_format INTEGER);
            INSERT INTO steps VALUES(5,17,3,null,'You have exhausted your quota',0);
            """)
            let gs = try scanner.sessions(host)[0]
            try expect(gs.phase == .quota,"read \(host.rawValue) quota event")
            try sql(file,"UPDATE steps SET step_type=15;")
            try expect(try scanner.single(gs).phase == .complete, "never parse assistant content as error")
            try sql(file,"UPDATE steps SET step_type=17;")
            try sql(index,"UPDATE conversation_summaries SET not_fully_idle=1;")
            try expect(try scanner.single(gs).phase == .active,"busy AG skipped")
            try sql(index,"UPDATE conversation_summaries SET not_fully_idle=0,killed=1;")
            try expect(try scanner.single(gs).phase == .stopped,"killed AG skipped")
            try sql(index,"UPDATE conversation_summaries SET killed=0,step_count=7;")
            try expect(try scanner.single(gs).phase == .unknown,"inconsistent AG snapshot")
            try sql(index,"UPDATE conversation_summaries SET step_count=6;")
            if host == .desktop {
                var plan = startedArray(gs)
                let j = plan.reserve(plan.watches[gs.id]!,inventory:inv(gs),quota:allowance(),now:now)!
                try store.write(plan)
                let cmd = base.appendingPathComponent("bin/agentapi")
                try FileManager.default.createDirectory(at:cmd.deletingLastPathComponent(),withIntermediateDirectories:true)
                let mock = """
                #!/bin/sh
                test "$1" = "send-message" || exit 11
                test "$2" = "--as-user" || exit 12
                test "$3" = "\(thread)" || exit 13
                test "$4" = "\(continuationPrompt)" || exit 14
                echo ok >> delivered
                echo '{"status":"ok"}'
                """
                try mock.write(to:cmd,atomically:true,encoding:.utf8)
                try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:cmd.path)
                let receiver = Receiver(paths:paths)
                var request = Wire(action:"resume",uuid:gs.uuid,event:gs.event,token:UUID())
                try expect(receiver.handle(request) == "invalid","bridge requires issued local token")
                request.token = j.token
                try sql(file,"UPDATE steps SET step_type=15;")
                try expect(receiver.handle(request) == "invalid","bridge rechecks completed conversation")
                try sql(file,"UPDATE steps SET step_type=17;")
                try expect(receiver.handle(request) == "sent","mock desktop agentapi delivery")
                try expect(receiver.handle(request) != "sent","no duplicate bridge delivery")
                let receipt = try String(contentsOf:temp.appendingPathComponent("delivered"),encoding:.utf8)
                try expect(receipt == "ok\n","exactly one delivery in test directory")
            }
            if host == .cli {
                var gl = startedArray(gs)
                let j = gl.reserve(gl.watches[gs.id]!,inventory:inv(gs),quota:allowance(),now:now)!
                try store.write(gl)
                var accepted = false
                runner.execute(j) { out in if case .accepted = out { accepted = true } } done: { err in if err != nil { accepted = false } }
                try expect(accepted && FileManager.default.fileExists(atPath:temp.appendingPathComponent("agy-sent").path),"mock agy exact-ID delivery")
            }
            try sql(index,"UPDATE conversations_fts SET archived=1;")
            try expect(try scanner.sessions(host).isEmpty,"archived AG hidden")
        }
    }
}

@main enum Main {
    static func main() async {
        if CommandLine.arguments.count > 1 {
            simulate(Array(CommandLine.arguments.dropFirst()))
            return
        }
        var suite = Suite()
        do {
            try suite.scheduling()
            try suite.parsing()
            try suite.localization()
            try await suite.providers()
            try suite.integration()
            print("PASS \(suite.count) assertions · all fixtures offline")
        } catch {
            print("FAIL after \(suite.count): \(error)")
            exit(1)
        }
    }
}

