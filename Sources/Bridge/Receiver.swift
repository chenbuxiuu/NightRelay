import Foundation
import Darwin

struct Receiver {
    var paths = Paths()
    func handle(_ req: Wire) -> String {
        if req.action == "ping" { return "ok" }
        guard let uuid = req.uuid, UUID(uuidString: uuid) != nil else { return "invalid" }
        let agent = paths.data(.desktop).appendingPathComponent("bin/agentapi")
        guard FileManager.default.isExecutableFile(atPath: agent.path) else { return "offline" }
        if req.action == "inspect" {
            do {
                let child = try Child(agent, ["get-conversation-metadata", uuid], at: paths.home, sidecar: true)
                let (code, data) = try child.collect(timeout: 8)
                let result = (try? JSONSerialization.jsonObject(with: data)) as? JSON
                return code == 0 && result?["error"] == nil ? "ok" : "unsupported"
            } catch { return "offline" }
        }
        guard req.action == "resume", let event = req.event, let token = req.token,
              let ledger = try? Store(paths: paths).read(), let end = ledger.end,
              let receipt = ledger.receipts[event], receipt.token == token,
              let session = try? Scanner(paths: paths).sessions(.desktop, only: uuid).first,
              session.event == event else { return "invalid" }
        let job = Job(session: session, token: token, allowManual: receipt.manualError, expires: end, fallback: false)
        do {
            _ = try Check(paths: paths).stillValid(job)
        } catch { return "invalid" }
        // A durable, exclusive one-use marker also protects the bridge against
        // duplicate local deliveries, including after a helper restart.
        let dir = paths.support.appendingPathComponent("Delivered")
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { return "offline" }
        let path = dir.appendingPathComponent(token.uuidString)
        let fd = open(path.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return "unknown" }
        close(fd)
        do {
            let child = try Child(agent, ["send-message", "--as-user", uuid, continuationPrompt], at: paths.home, sidecar: true)
            let (status, data) = try child.collect(timeout: 22)
            let result = (try? JSONSerialization.jsonObject(with: data)) as? JSON
            guard status == 0, result?["error"] == nil else { return "unknown" }
            return "sent"
        } catch { return "unknown" }
    }
    func listen() throws {
        guard ProcessInfo.processInfo.environment["ANTIGRAVITY_LS_ADDRESS"]?.isEmpty == false else {
            throw RelayError("error.bridgeLaunch")
        }
        let lock = try SingleInstance(paths: paths, name: "bridge")
        defer { withExtendedLifetime(lock) {} }
        let sock = try LocalWire.socket(2)
        defer { close(sock) }
        _ = umask(0o077)
        let path = paths.socket.path
        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid == geteuid() else { throw RelayError("error.pathInUse") }
            unlink(path)
        }
        try LocalWire.address(path) { Darwin.bind(sock, $0, $1) }
        defer { unlink(path) }
        guard Darwin.listen(sock, 8) == 0 else { throw RelayError("error.listen") }
        while true {
            let fd = Darwin.accept(sock, nil, nil)
            if fd < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                break
            }
            defer { close(fd) }
            LocalWire.configure(fd, 2)
            guard LocalWire.sameUser(fd), var request = try? LocalWire.receive(fd) else { continue }
            request.result = handle(request)
            try? LocalWire.send(request, fd)
        }
    }
}
