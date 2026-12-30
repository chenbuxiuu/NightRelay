import Darwin
import Foundation

// Local IPC only. The helper never exports Antigravity credentials and has
// no operation for submitting arbitrary prompts or creating a conversation.
struct Wire: Codable {
    var action: String
    var uuid: String?
    var event: String?
    var token: UUID?
    var result: String?
}
enum LocalWire {
    static func socket(_ timeout: Int) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw RelayError("error.socket") }
        configure(fd, timeout)
        return fd
    }
    static func configure(_ fd: Int32, _ seconds: Int) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var yes: Int32 = 1
        var t = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout.size(ofValue: t)))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout.size(ofValue: t)))
    }
    static func sameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }
    static func address(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw RelayError("error.socketPath") }
        withUnsafeMutableBytes(of: &address.sun_path) { dest in
            bytes.withUnsafeBytes { dest.copyBytes(from: $0) }
        }
        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { throw RelayError("error.bridgeDisabled") }
    }
    static func send(_ message: Wire, _ fd: Int32) throws {
        var body = try JSONEncoder().encode(message)
        body.append(10)
        let written = body.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        guard written == body.count else { throw RelayError("error.lost") }
    }
    static func receive(_ fd: Int32) throws -> Wire {
        var bytes = [UInt8](repeating: 0, count: 1024)
        var input = Data()
        while input.count < 2048 {
            let n = bytes.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, $0.count, 0) }
            guard n > 0 else { break }
            input.append(contentsOf: bytes.prefix(n))
            if input.last == 10 { return try JSONDecoder().decode(Wire.self, from: input) }
        }
        throw RelayError("error.noReceipt")
    }
    static func call(_ req: Wire, paths: Paths, timeout: Int) throws -> String {
        let fd = try socket(timeout)
        defer { close(fd) }
        try address(paths.socket.path) { Darwin.connect(fd, $0, $1) }
        guard sameUser(fd) else { throw RelayError("error.user") }
        try send(req, fd)
        let reply = try receive(fd)
        guard reply.action == req.action, reply.token == req.token, let result = reply.result else {
            throw RelayError("error.receipt")
        }
        return result
    }
    static func online(_ paths: Paths) -> Bool {
        (try? call(Wire(action: "ping"), paths: paths, timeout: 1)) == "ok"
    }
}

enum Connector {
    static func installed(_ p: Paths) -> Bool {
        FileManager.default.isExecutableFile(atPath: p.helper.path) && FileManager.default.fileExists(atPath: p.config.path)
    }
    static func install(_ p: Paths, from helper: URL, ui: Localizer = LanguageCatalog.bundled.defaultUI) throws {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw RelayError("error.bridgeMissing") }
        try p.prepare()
        let fm = FileManager.default
        let folder = p.config.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if fm.fileExists(atPath: p.config.path) {
            guard let old = try? JSONSerialization.jsonObject(with: Data(contentsOf: p.config)) as? JSON,
                  old["command"] as? String == p.helper.path else { throw RelayError("error.bridgeExists") }
        }
        let executable = try Data(contentsOf: helper)
        if (try? Data(contentsOf: p.helper)) != executable {
            try executable.write(to: p.helper, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: p.helper.path)
        }
        let manifest: JSON = [
            "display_name": "NightRelay",
            "description": ui("bridge.description"),
            "command": p.helper.path, "args": [] as [String], "restart_policy": "on-failure"
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: p.config, options: .atomic)
    }
}

struct Check {
    let paths: Paths
    var providers: ProviderRegistry = .builtIn
    func stillValid(_ job: Job) throws -> Session {
        func authorized() -> Bool {
            let now = Date()
            return now < job.expires && Store(paths: paths).permits(event: job.session.event, token: job.token, now: now)
        }
        guard authorized() else { throw RelayError("error.canceled") }
        let s = try Scanner(paths: paths, providers: providers).single(job.session)
        let now = Date()
        guard let host = providers.resume(for: s.host),
              s.event == job.session.event, s.input == job.session.input, s.account == job.session.account,
              s.model == job.session.model, (s.retryAt ?? .distantPast) <= now,
              host.usage != nil || host.readyWithoutUsage(s, now: now),
              s.phase == .quota || (job.allowManual && s.phase == .failed && s.manualEligible) else {
            throw RelayError("error.taskEnded")
        }
        // Looking up a session can take long enough for the user to cancel.
        guard authorized() else { throw RelayError("error.canceled") }
        return s
    }
}
