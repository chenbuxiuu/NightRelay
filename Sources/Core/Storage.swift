import Foundation

struct Paths {
    var home = FileManager.default.homeDirectoryForCurrentUser
    // Test fixtures can inject local protocol simulators, without touching the
    // real account. Production callers use only the installed tool paths.
    var programs: [Service: URL]? = nil
    var support: URL { home.appendingPathComponent("Library/Application Support/NightRelay", isDirectory: true) }
    var ledger: URL { support.appendingPathComponent("watch.json") }
    var languages: URL { support.appendingPathComponent("Languages", isDirectory:true) }
    var helper: URL { support.appendingPathComponent("RelayBridge") }
    var config: URL { home.appendingPathComponent(".gemini/config/sidecars/nightrelay/sidecar.json") }
    var socket: URL { support.appendingPathComponent("bridge.sock") }
    var codex: URL? {
        if let programs { return programs[.codex] }
        return executable([
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex", home.path + "/.local/bin/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ])
    }
    var agy: URL? {
        if let programs { return programs[.google] }
        var opts = [home.path + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        if let bin = Bundle.main.executableURL {
            opts.append(bin.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/agy").path)
            opts.append(bin.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".tools/agy").path)
        }
        return executable(opts)
    }
    private func executable(_ paths: [String]) -> URL? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
    enum BuiltinFolder: String {
        case codex = ".codex"
        case desktop = ".gemini/antigravity"
        case cli = ".gemini/antigravity-cli"
    }
    func data(_ folder: BuiltinFolder) -> URL { home.appendingPathComponent(folder.rawValue, isDirectory: true) }
    func prepare() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
    }
}

struct Store {
    var paths: Paths
    func read(providers: ProviderRegistry = .builtIn) throws -> Ledger {
        guard FileManager.default.fileExists(atPath: paths.ledger.path) else {
            return Ledger(settings: Preferences(automatic: Set(providers.resumes.map(\.id))))
        }
        let contents = try Data(contentsOf: paths.ledger)
        return try JSONDecoder().decode(Ledger.self, from: contents)
    }
    func write(_ ledger: Ledger) throws {
        try paths.prepare()
        let data = try JSONEncoder().encode(ledger)
        try data.write(to: paths.ledger, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.ledger.path)
        // Ensure a claim reaches the disk before any process can send input.
        let file = try FileHandle(forWritingTo: paths.ledger)
        defer { try? file.close() }
        try file.synchronize()
    }
    func permits(event: String, token: UUID, now: Date = Date()) -> Bool {
        guard let v = try? read(), v.running(now), let receipt = v.receipts[event],
              receipt.token == token, receipt.state == "reserved", now.timeIntervalSince(receipt.at) < 90,
              v.watches[receipt.key]?.event == event else { return false }
        return true
    }
}

final class SingleInstance {
    private let fd: Int32
    init(paths: Paths, name: String = "nightrelay") throws {
        try paths.prepare()
        let file = paths.support.appendingPathComponent(name + ".lock")
        fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw RelayError("error.lock") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw RelayError("error.instance")
        }
    }
    deinit { close(fd) }
}
