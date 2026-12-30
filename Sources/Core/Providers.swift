import Foundation

struct ProviderIcon: Hashable {
    var symbol: String?
    var light: String?
    var dark: String?
    var app: String?
    var bundleID: String?
}
enum UsageAccent { case standard, neutral, ocean }

/// A read-only integration needs no session access. Keep blocking I/O off
/// the cooperative executor, as in the two built-in CLI adapters.
protocol UsageProvider: Sendable {
    var id: Service { get }
    var name: String { get }
    var icon: ProviderIcon { get }
    var accent: UsageAccent { get }
    func fetchUsage(paths: Paths) async throws -> Quota
    func applicableBuckets(in quota: Quota, for session: Session) -> [Bucket]
}
extension UsageProvider {
    var icon: ProviderIcon { ProviderIcon() }
    var accent: UsageAccent { .standard }
    func applicableBuckets(in quota: Quota, for session: Session) -> [Bucket] { quota.buckets }
}

/// A host discovers its own sessions and delivers to the original turn.
/// Several hosts may reference the same usage service. An explicit nil
/// requires a positive readiness decision from the host itself.
protocol ResumeProvider: Sendable {
    var id: Host { get }
    var name: String { get }
    var usage: Service? { get }
    var allowsOffline: Bool { get }
    var keepsAwakeDuringResume: Bool { get }
    func blocker(paths: Paths) -> Message?
    func readyWithoutUsage(_ session: Session, now: Date) -> Bool
    func sessions(paths: Paths, only: String?) throws -> [Session]
    func resume(_ job: Job, context: ResumeContext) throws -> Message?
}
extension ResumeProvider {
    var allowsOffline: Bool { false }
    var keepsAwakeDuringResume: Bool { true }
    func blocker(paths: Paths) -> Message? { nil }
    func readyWithoutUsage(_ session: Session, now: Date) -> Bool { false }
}

/// Registration order is the display order. Invalid bindings must never
/// silently switch a monitored host to another account or to offline mode.
struct ProviderRegistry: Sendable {
    static let builtIn: ProviderRegistry = {
        do {
            return try ProviderRegistry(
                usages: [CodexUsage(), AntigravityUsage()],
                resumes: [CodexResume(), AntigravityDesktopResume(), AntigravityCLIResume()]
            )
        } catch { preconditionFailure("Invalid built-in provider registration: \(error)") }
    }()

    enum RegistrationError: Error {
        case invalidID(String), duplicateID(String), missingUsage(Host, Service)
    }
    let usages: [any UsageProvider]
    let resumes: [any ResumeProvider]

    init(usages: [any UsageProvider] = [], resumes: [any ResumeProvider] = []) throws {
        func validate(_ ids: [String]) throws {
            var seen = Set<String>()
            for id in ids {
                // '/' delimits the persisted host/session/revision keys.
                guard !id.isEmpty, !id.contains("/"), !id.contains(where: \.isWhitespace) else {
                    throw RegistrationError.invalidID(id)
                }
                guard seen.insert(id).inserted else { throw RegistrationError.duplicateID(id) }
            }
        }
        try validate(usages.map { $0.id.rawValue })
        try validate(resumes.map { $0.id.rawValue })
        for host in resumes {
            if let id = host.usage, !usages.contains(where: { $0.id == id }) {
                throw RegistrationError.missingUsage(host.id, id)
            }
        }
        self.usages = usages
        self.resumes = resumes
    }
    func usage(for id: Service) -> (any UsageProvider)? { usages.first { $0.id == id } }
    func resume(for id: Host) -> (any ResumeProvider)? { resumes.first { $0.id == id } }
}
