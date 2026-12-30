import Foundation

/// One synchronous handoff. Providers call beginSubmission immediately before
/// sending and report once the receipt is known, before any long observation.
final class ResumeContext {
    let check: Check
    var paths: Paths { check.paths }
    private let job: Job
    private var onOutcome: ((Outcome) -> Void)?
    fileprivate private(set) var submitted = false
    var acknowledged: Bool { onOutcome == nil }

    fileprivate init(job: Job, check: Check, outcome: @escaping (Outcome) -> Void) {
        self.job = job
        self.check = check
        self.onOutcome = outcome
    }

    func beginSubmission() throws {
        guard !submitted, !acknowledged else { throw RelayError("error.canceled") }
        // Probe from the submitting app only. The desktop bridge also uses
        // Check and must not try to ping its own single-threaded socket.
        guard let provider = check.providers.resume(for: job.session.host) else { throw RelayError("gate.unreadable") }
        if let reason = provider.blocker(paths: paths) { throw RelayError(reason) }
        _ = try check.stillValid(job)
        submitted = true
    }

    func report(_ verdict: Outcome) {
        guard let callback = onOutcome else { return }
        onOutcome = nil
        callback(verdict)
    }
}

struct Runner {
    var paths: Paths
    var providers: ProviderRegistry = .builtIn

    // Delivery and observation have separate callbacks. A failure after the
    // first possible submission cannot make this turn safe to retry.
    func execute(_ job: Job, outcome: @escaping (Outcome) -> Void, done: (Message?) -> Void) {
        let check = Check(paths: paths, providers: providers)
        let context = ResumeContext(job: job, check: check, outcome: outcome)
        do {
            guard let provider = providers.resume(for: job.session.host) else { throw RelayError("gate.unreadable") }
            var current = job
            current.session = try check.stillValid(job)
            let issue = try provider.resume(current, context: context)
            if !context.acknowledged { context.report(.uncertain("error.serviceReceipt")) }
            done(issue)
        } catch {
            let reason = (error as? RelayError)?.message ?? "error.localConnection"
            if context.acknowledged {
                done(reason)
            } else {
                context.report(context.submitted ? .uncertain("error.serviceReceipt") : .notSent(reason))
                done(nil)
            }
        }
    }
}
