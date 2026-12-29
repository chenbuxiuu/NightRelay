import Foundation

struct Runner {
    var paths: Paths
    var desktop: DesktopCodex? = nil
    // The two callbacks are separate: once an input might have been submitted
    // the same turn must never be retried even if observation fails later.
    func execute(_ job: Job, outcome: (Outcome) -> Void, done: (Message?) -> Void) {
        var submitted = false
        var acknowledged = false
        let check = Check(paths: paths)
        do {
            let s = try check.stillValid(job)
            switch s.host {
            case .codex:
                guard let codex = paths.codex else { throw RelayError("error.missingCodex") }
                let client = try CodexRPC(codex, home: paths.home, experimental: job.inApp)
                if job.inApp {
                    let verdict = try (desktop ?? DesktopCodex(paths: paths)).send(job, client)
                    client.child.stop()
                    outcome(verdict)
                    done(nil)
                    return
                }
                try client.prepare(s)
                _ = try check.stillValid(job)
                submitted = true
                let id = try client.startTurn(s, token: job.token)
                acknowledged = true
                outcome(.accepted)
                let issue = try client.observe(id)
                // end the private app-server before telling the desktop it can resume
                client.child.stop()
                done(issue)
            case .desktop:
                guard LocalWire.online(paths) else { throw RelayError("error.bridgeNotReady") }
                _ = try check.stillValid(job)
                submitted = true
                let reply = try LocalWire.call(Wire(action: "resume", uuid: s.uuid, event: s.event, token: job.token),
                                               paths: paths, timeout: 28)
                switch reply {
                case "invalid": outcome(.notSent("error.sessionChanged"))
                case "offline": outcome(.notSent("error.bridgeOffline"))
                case "sent": outcome(.accepted)
                default: outcome(.uncertain("error.desktopReceipt"))
                }
                done(nil)
            case .cli:
                guard let agy = paths.agy else { throw RelayError("error.agyMissing") }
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
                _ = try check.stillValid(job)
                let child = try Child(agy, ["--conversation", s.uuid, "--sandbox", "--disable-slash-commands",
                                            "--output-format", "stream-json", "-p", continuationPrompt], at: cwd)
                submitted = true
                child.closeInput()
                let end = Date().addingTimeInterval(24 * 3600)
                while let packet = try child.line(until: end) {
                    guard let name = packet["event"] as? String else { continue }
                    let item = packet[name] as? JSON
                    if let id = item?["conversation_id"] as? String, !id.isEmpty, id != s.uuid {
                        throw RelayError("error.idMismatch")
                    }
                    if name == "init", item?["conversation_id"] as? String == s.uuid, !acknowledged {
                        acknowledged = true
                        outcome(.accepted)
                    }
                    if name == "result" {
                        let ok = item?["status"] as? String == "SUCCESS" && item?["conversation_id"] as? String == s.uuid
                        if !acknowledged { outcome(ok ? .accepted : .uncertain("error.cliReceipt")) }
                        done(ok ? nil : "error.cliStopped")
                        return
                    }
                }
                throw RelayError("error.cliResult")
            }
        } catch {
            let reason = (error as? RelayError)?.message ?? "error.localConnection"
            if !acknowledged {
                outcome(submitted ? .uncertain("error.serviceReceipt") : .notSent(reason))
            }
            done(acknowledged ? reason : nil)
        }
    }
}

