import Foundation
import Darwin

/// Subprocess transport. No shell, no persistent stdout/stderr, no inherited
/// terminal, and a hard cap on the bytes buffered for a single frame.
final class Child {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var eof = false
    private var inputClosed = false
    private var stopped = false
    private let maxBytes = 8 * 1024 * 1024
    init(_ executable: URL, _ arguments: [String], at cwd: URL, sidecar: Bool = false) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin",
                       home + "/.local/bin", env["PATH"] ?? ""].joined(separator: ":")
        if !sidecar {
            // Never let an inherited API key silently change a subscription job to paid API usage.
            for name in ["OPENAI_API_KEY", "CODEX_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY",
                         "CODEX_THREAD_ID", "CODEX_HOME", "ANTIGRAVITY_API_KEY"] { env.removeValue(forKey: name) }
        }
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }
    deinit { stop() }
    func closeInput() {
        if !inputClosed { try? input.fileHandleForWriting.close(); inputClosed = true }
    }
    func stop() {
        guard !stopped else { return }
        stopped = true
        closeInput()
        if process.isRunning {
            let deadline = Date().addingTimeInterval(0.4)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.025) }
            if process.isRunning {
                process.terminate()
                let deadline = Date().addingTimeInterval(1)
                while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.025) }
                if process.isRunning {
                    _ = kill(process.processIdentifier, SIGKILL)
                    process.waitUntilExit()
                }
            }
        }
        try? output.fileHandleForReading.close()
    }
    func write(_ message: JSON) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        guard !inputClosed, process.isRunning, data.count <= 4096 else { throw RelayError("error.connectionClosed") }
        try input.fileHandleForWriting.write(contentsOf: data)
    }
    private func pump(until end: Date) throws {
        let remaining = end.timeIntervalSinceNow
        guard remaining > 0 else { throw RelayError("error.timeout") }
        let fd = output.fileHandleForReading.fileDescriptor
        var p = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
        let rc = Darwin.poll(&p, 1, Int32(min(ceil(remaining * 1000), 60000)))
        if rc < 0, errno == EINTR { return }
        guard rc >= 0 else { throw RelayError("error.readReply") }
        if rc == 0 { return }
        var bytes = [UInt8](repeating: 0, count: 65536)
        let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if n < 0 && (errno == EINTR || errno == EAGAIN) { return }
        guard n >= 0 else { throw RelayError("error.readReply") }
        if n == 0 { eof = true; return }
        guard buffer.count + n <= maxBytes else { throw RelayError("error.replySize") }
        buffer.append(contentsOf: bytes.prefix(n))
    }
    func line(until end: Date) throws -> JSON? {
        while true {
            if let next = buffer.firstIndex(of: 10) {
                let body = Data(buffer[..<next])
                buffer.removeSubrange(...next)
                if body.isEmpty { continue }
                guard let dict = try JSONSerialization.jsonObject(with: body) as? JSON else { throw RelayError("error.replyFormat") }
                return dict
            }
            if eof {
                if buffer.isEmpty { return nil }
                defer { buffer = Data() }
                return try JSONSerialization.jsonObject(with: buffer) as? JSON
            }
            try pump(until: end)
        }
    }
    func collect(timeout: TimeInterval) throws -> (Int32, Data) {
        closeInput()
        let deadline = Date().addingTimeInterval(timeout)
        while !eof { try pump(until: deadline) }
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.015) }
        guard !process.isRunning else { throw RelayError("error.exit") }
        return (process.terminationStatus, buffer)
    }
}

final class CodexRPC {
    let child: Child
    private var counter = 0
    init(_ exe: URL, home: URL, experimental: Bool = false) throws {
        child = try Child(exe, ["app-server", "--stdio"], at: home)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
        var params: JSON = ["clientInfo": ["name": "nightrelay", "version": version]]
        if experimental { params["capabilities"] = ["experimentalApi": true] }
        _ = try request("initialize", params)
        try child.write(["method": "initialized"])
    }
    func request(_ method: String, _ params: JSON? = nil, timeout: TimeInterval = 25) throws -> JSON {
        counter += 1
        let id = counter
        var payload: JSON = ["method": method, "id": id]
        if let params { payload["params"] = params }
        try child.write(payload)
        let end = Date().addingTimeInterval(timeout)
        while let data = try child.line(until: end) {
            if data["method"] != nil {
                if data["id"] != nil { try reject(data) }
                continue
            }
            guard data["id"] as? Int == id else { continue }
            if let result = data["result"] as? JSON { return result }
            let description = ((data["error"] as? JSON)?["message"] as? String ?? "").lowercased()
            if description.contains("lock") || description.contains("another") || description.contains("busy") {
                throw RelayError("error.codexBusy")
            }
            if description.contains("login") || description.contains("auth") { throw RelayError("error.codexLogin") }
            // Keep a useful failure location without saving raw provider
            // messages, which may contain file paths or account details.
            let step: Message
            switch method {
            case "account/rateLimits/read": step = "error.rpcQuota"
            case "thread/turns/list": step = "error.rpcTurn"
            case "thread/resume": step = "error.rpcResume"
            case "thread/queue/list": step = "error.rpcReadQueue"
            case "thread/queue/add", "thread/queue/delete": step = "error.rpcQueue"
            case "turn/start": step = "error.rpcStart"
            default: step = "error.rpcService"
            }
            let code = ((data["error"] as? JSON)?["code"] as? Int).map {
                Message("error.rpcCode", ["code": .literal(String($0))])
            } ?? .literal("")
            throw RelayError(Message("error.rpc", ["step": step, "code":code]))
        }
        throw RelayError("error.codexOffline")
    }
    func readLimits() throws -> Quota { try Quotas.codex(request("account/rateLimits/read")) }
    func lastTurn(_ id: String) throws -> JSON {
        let result = try request("thread/turns/list", ["threadId": id, "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"])
        guard let turn = (result["data"] as? [JSON])?.first else { throw RelayError("error.missingTurn") }
        return turn
    }
    func queued(_ id: String) throws -> [JSON] {
        let response = try request("thread/queue/list", ["threadId": id])
        guard let entries = response["data"] as? [JSON] else { throw RelayError("error.queueCheck") }
        return entries
    }
    func verifyTurn(_ session: Session) throws {
        let turn = try lastTurn(session.uuid)
        guard turn["id"] as? String == session.revision,
              turn["status"] as? String == "failed",
              (turn["error"] as? JSON)?["codexErrorInfo"] as? String == "usageLimitExceeded" else {
            throw RelayError("error.taskChanged")
        }
    }
    func prepare(_ session: Session) throws {
        try verifyTurn(session)
        let resumed = try request("thread/resume", ["threadId": session.uuid, "excludeTurns": true])
        guard let thread = resumed["thread"] as? JSON, thread["id"] as? String == session.uuid,
              let type = (thread["status"] as? JSON)?["type"] as? String, ["idle", "systemError"].contains(type),
              thread["ephemeral"] as? Bool != true else { throw RelayError("error.notIdle") }
        try verifyTurn(session)
        try verifyLimits(session)
    }
    func verifyLimits(_ session: Session) throws {
        let limits = try readLimits()
        if let a = session.account, a != limits.account { throw RelayError("error.accountChanged") }
        let applicable = limits.applicable(to: session)
        guard !applicable.isEmpty, applicable.allSatisfy(\.isAvailable) else { throw RelayError("error.notReset") }
    }
    func startTurn(_ session: Session, token: UUID) throws -> String {
        let result = try request("turn/start", ["threadId": session.uuid, "clientUserMessageId": token.uuidString.lowercased(),
                                                "input": [["type": "text", "text": continuationPrompt]]])
        guard let turn = result["turn"] as? JSON, let id = turn["id"] as? String, !id.isEmpty else {
            throw RelayError("error.turnReceipt")
        }
        return id
    }
    /// Keep stdio attached for the duration of the run. Never approve a tool
    /// call or fabricate a user answer on behalf of someone who is asleep.
    func observe(_ id: String) throws -> Message? {
        let end = Date().addingTimeInterval(24 * 3600)
        var needsReview = false
        while let data = try child.line(until: end) {
            if data["id"] != nil && data["method"] != nil {
                needsReview = true
                try reject(data)
            }
            guard data["method"] as? String == "turn/completed", let params = data["params"] as? JSON,
                  let turn = params["turn"] as? JSON, turn["id"] as? String == id else { continue }
            if needsReview { return "error.inputRequired" }
            return turn["status"] as? String == "completed" ? nil : "error.turnStopped"
        }
        throw RelayError("error.codexClosed")
    }
    private func reject(_ data: JSON) throws {
        guard let id = data["id"] else { return }
        switch data["method"] as? String {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            try child.write(["id": id, "result": ["decision": "decline"]])
        case "item/permissions/requestApproval":
            try child.write(["id": id, "result": ["permissions": [:] as JSON, "scope": "turn"] as JSON])
        default:
            try child.write(["id": id, "error": ["code": -32601, "message": "User interaction required"] as JSON])
        }
    }
}

struct UsageReader {
    let paths: Paths
    func fetch(_ service: Service) -> Quota {
        do {
            switch service {
            case .codex:
                guard let program = paths.codex else { throw RelayError("error.missingCodex") }
                return try CodexRPC(program, home: paths.home).readLimits()
            case .google:
                guard let program = paths.agy else { throw RelayError("error.missingAgy") }
                let child = try Child(program, ["usage", "--json"], at: paths.home)
                let (status, bytes) = try child.collect(timeout: 40)
                guard status == 0, let obj = try JSONSerialization.jsonObject(with: bytes) as? JSON else {
                    throw RelayError("error.agNetwork")
                }
                return try Quotas.google(obj)
            }
        } catch let e as RelayError { return .unavailable(e.message) }
        catch { return .unavailable("error.usage") }
    }
}

