import Foundation
@main enum LiveCheck {
    static func main() async throws {
        let paths = Paths()
        let inv = Scanner(paths: paths).load()
        print("scan issues", inv.issues)
        let saved = try Store(paths: paths).read()
        let ui = LanguageCatalog.bundled.addingFiles(in:paths.languages).selected(saved.settings.language)
        print("watch active", saved.running(Date()), "end", saved.end.map { ui.time($0, withSeconds: true) } ?? "-", "watches", saved.watches.count)
        print("bridge", try LocalWire.call(Wire(action:"ping"), paths: paths, timeout: 3))
        if let session = inv.sessions.first(where: { $0.host == .desktop }) {
            print("desktop inspect", try LocalWire.call(Wire(action:"inspect",uuid:session.uuid), paths:paths, timeout:10))
        }
        for provider in ProviderRegistry.builtIn.usages {
            let quota = await UsageReader(paths: paths).fetch(provider.id)
            print("usage", provider.name, quota.error ?? "OK", quota.buckets.count, "groups", quota.buckets.map { $0.windows.map(\.name) })
        }
    }
}
