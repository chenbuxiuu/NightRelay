import Foundation

struct CodexResume: ResumeProvider {
    let id: Host = .codex
    let name = "Codex"
    let usage: Service? = .codex
    var desktop: DesktopCodex?

    func sessions(paths: Paths, only: String?) throws -> [Session] {
        try LocalSessions.codex(paths: paths, only: only)
    }

    func blocker(paths: Paths) -> Message? {
        paths.codex == nil ? "error.missingCodex" : nil
    }

    func resume(_ job: Job, context: ResumeContext) throws -> Message? {
        let paths = context.paths
        guard let codex = paths.codex else { throw RelayError("error.missingCodex") }
        let client = try CodexRPC(codex, home: paths.home, experimental: job.inApp)
        if job.inApp {
            let desktop = self.desktop ?? DesktopCodex(paths: paths)
            let verdict = try desktop.send(job, client, context: context)
            client.child.stop()
            context.report(verdict)
            return nil
        }
        // Release the writer before Runner signals completion, even on errors.
        defer { client.child.stop() }
        try client.prepare(job.session)
        try context.beginSubmission()
        let turn = try client.startTurn(job.session, token: job.token)
        context.report(.accepted)
        return try client.observe(turn)
    }
}

struct AntigravityDesktopResume: ResumeProvider {
    let id: Host = .desktop
    let name = "Antigravity"
    let usage: Service? = .google
    let allowsOffline = true
    let keepsAwakeDuringResume = false

    func sessions(paths: Paths, only: String?) throws -> [Session] {
        try LocalSessions.google(id, base: paths.data(.desktop), only: only)
    }

    func blocker(paths: Paths) -> Message? {
        LocalWire.online(paths) ? nil : "gate.connect"
    }

    func resume(_ job: Job, context: ResumeContext) throws -> Message? {
        let paths = context.paths
        let s = job.session
        try context.beginSubmission()
        let request = Wire(action: "resume", uuid: s.uuid, event: s.event, token: job.token)
        switch try LocalWire.call(request, paths: paths, timeout: 28) {
        case "invalid": context.report(.notSent("error.sessionChanged"))
        case "offline": context.report(.notSent("error.bridgeOffline"))
        case "sent": context.report(.accepted)
        default: context.report(.uncertain("error.desktopReceipt"))
        }
        return nil
    }
}

struct AntigravityCLIResume: ResumeProvider {
    let id: Host = .cli
    let name = "Antigravity CLI"
    let usage: Service? = .google
    let allowsOffline = true

    func sessions(paths: Paths, only: String?) throws -> [Session] {
        try LocalSessions.google(id, base: paths.data(.cli), only: only)
    }

    func blocker(paths: Paths) -> Message? {
        paths.agy == nil ? "error.missingAgy" : nil
    }

    func resume(_ job: Job, context: ResumeContext) throws -> Message? {
        let s = job.session
        guard let agy = context.paths.agy else { throw RelayError("error.agyMissing") }
        guard s.folder.hasPrefix("/"), FileManager.default.fileExists(atPath: s.folder) else {
            throw RelayError("error.cwd")
        }
        let cwd = URL(fileURLWithPath: s.folder, isDirectory: true)
        let list = try Child(agy, ["conversations", "list", "--limit", "0"], at: cwd)
        let (code, data) = try list.collect(timeout: 15)
        let rows = String(decoding: data, as: UTF8.self).split(separator: "\n")
        guard code == 0, rows.contains(where: { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            return fields.count >= 6 && fields.first == Substring(s.uuid) && fields[5] == "idle"
        }) else { throw RelayError("error.cliBusy") }

        try context.beginSubmission()
        let child: Child
        do {
            child = try Child(agy, ["--conversation", s.uuid, "--sandbox", "--disable-slash-commands",
                                    "--output-format", "stream-json", "-p", continuationPrompt], at: cwd)
        } catch {
            // Process.run failed, so the command never reached the CLI.
            context.report(.notSent((error as? RelayError)?.message ?? "error.localConnection"))
            return nil
        }
        child.closeInput()
        let end = Date().addingTimeInterval(24 * 3600)
        while let packet = try child.line(until: end) {
            guard let name = packet["event"] as? String else { continue }
            let item = packet[name] as? JSON
            if let id = item?["conversation_id"] as? String, !id.isEmpty, id != s.uuid {
                throw RelayError("error.idMismatch")
            }
            if name == "init", item?["conversation_id"] as? String == s.uuid {
                context.report(.accepted)
            }
            if name == "result" {
                let ok = item?["status"] as? String == "SUCCESS" && item?["conversation_id"] as? String == s.uuid
                if !context.acknowledged { context.report(ok ? .accepted : .uncertain("error.cliReceipt")) }
                return ok ? nil : "error.cliStopped"
            }
        }
        throw RelayError("error.cliResult")
    }
}
