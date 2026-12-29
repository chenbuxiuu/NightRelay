import Foundation

/// Store intent, not the language that happened to be active on a worker thread.
/// Literal values (paths, IDs and provider data) never become template syntax.
enum Message: Codable, Equatable, ExpressibleByStringLiteral, CustomStringConvertible {
    case keyed(String, [String: Message])
    case literal(String)
    case time(Date, relativeTo: Date, seconds: Bool = false)

    init(_ key: String, _ arguments: [String: Message] = [:]) { self = .keyed(key, arguments) }
    init(stringLiteral value: String) { self.init(value) }
    var description: String { LanguageCatalog.bundled.defaultUI.render(self) }

    // Older versions of the Mac app and the installed sidecar share watch.json.
    // Keep their plain strings intact, and translate known pre-1.3 messages when displaying them.
    static func legacy(_ text: String) -> Message {
        let source = LanguageCatalog.bundled.defaultUI
        if let key = legacyKeys[text] { return Message(key) }
        for key in ["log.notSent", "log.uncertain", "log.started", "log.extended", "log.late", "log.reset", "error.file"] {
            guard let pattern = source.strings[key], let start = pattern.firstIndex(of: "{"),
                  let end = pattern.firstIndex(of: "}"), start < end else { continue }
            let before = pattern[..<start], after = pattern[pattern.index(after: end)...]
            guard text.hasPrefix(before), text.hasSuffix(after), text.count > before.count + after.count else { continue }
            let name = String(pattern[pattern.index(after: start)..<end])
            let value = String(text.dropFirst(before.count).dropLast(after.count))
            let argument = name == "reason" ? legacyKeys[value].map { Message($0) } : nil
            return Message(key, [name: argument ?? .literal(value)])
        }
        return .literal(text)
    }
    private static let legacyKeys: [String: String] = {
        var keys = Dictionary(LanguageCatalog.bundled.defaultUI.strings
            .filter { $0.key.hasPrefix("error.") || $0.key.hasPrefix("log.") }
            .map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        // Plain-text receipts from before the app name was unified can still be on disk.
        keys["本轮续跑结束，夜航已释放会话。可回 Codex 点「重试」"] = "log.released"
        keys["另一个夜航实例正在运行"] = "error.instance"
        return keys
    }()
}

struct Localizer: Identifiable, Equatable {
    let id: String
    let name: String
    let strings: [String: String]
    var incomplete = false
    var locale: Locale { Locale(identifier: id) }
    var rightToLeft: Bool { locale.language.characterDirection == .rightToLeft }
    private static let token = try! NSRegularExpression(pattern: #"\{([A-Za-z][A-Za-z0-9_]*)\}"#)
    static func parameters(_ text: String) -> Set<String> {
        let source = text as NSString
        return Set(token.matches(in: text, range: NSRange(location: 0, length: source.length))
            .map { source.substring(with: $0.range(at: 1)) })
    }
    func callAsFunction(_ key: String, _ arguments: [String: String] = [:]) -> String {
        guard let pattern = strings[key] else { return key }
        guard !arguments.isEmpty else { return pattern }
        let source = pattern as NSString
        let output = NSMutableString(string: pattern)
        for match in Self.token.matches(in: pattern, range: NSRange(location: 0, length: source.length)).reversed() {
            let name = source.substring(with: match.range(at: 1))
            if let value = arguments[name] { output.replaceCharacters(in: match.range, with: value) }
        }
        return output as String
    }

    func render(_ message: Message) -> String {
        switch message {
        case .keyed(let key, let args): return self(key, args.mapValues { render($0) })
        case .literal(let text): return text
        case .time(let date, let now, let seconds): return time(date, relativeTo: now, withSeconds: seconds)
        }
    }
    func time(_ date: Date, relativeTo now: Date = Date(), withSeconds: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(withSeconds ? "jmmss" : "jmm")
        let clock = f.string(from: date)
        let cal = Calendar.current
        if cal.isDate(now, inSameDayAs: date) { return clock }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(tomorrow, inSameDayAs: date) {
            return self("time.tomorrow", ["time": clock])
        }
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return self("time.date", ["date": f.string(from: date), "time": clock])
    }

    // Compact 24-hour labels keep the two independent reset times inside their rings' columns.
    private func quotaTime(_ date: Date, relativeTo now: Date) -> String {
        let calendar = Calendar.current
        let clock = String(format: "%02d:%02d", calendar.component(.hour, from: date),
                           calendar.component(.minute, from: date))
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        return "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date)) \(clock)"
    }
    func quotaRefresh(_ checked: Date, relativeTo now: Date) -> String {
        self("usage.updated", ["time": quotaTime(checked, relativeTo: now)])
    }
    func quotaReset(_ reset: Date?, relativeTo now: Date) -> String {
        guard let reset else { return self("usage.noReset") }
        guard reset > now else { return self("usage.resetPending") }
        return self("usage.reset", ["time": quotaTime(reset, relativeTo: now)])
    }
}

/// Every *.json file contributes one language. No registration list is required.
/// External files supply presentation strings only. No format strings or commands are evaluated.
struct LanguageCatalog: Equatable {
    static let defaultID = "zh-Hans"
    static let bundledDirectory: URL = {
        #if TEST_RESOURCES
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Languages")
        #else
        return (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("Languages")
        #endif
    }()
    static let bundled = LanguageCatalog(directory: bundledDirectory)
    private(set) var languages: [Localizer] = []
    private(set) var skipped: [String] = []

    var defaultUI: Localizer {
        languages.first { $0.id == Self.defaultID } ?? languages.first ?? Localizer(id: "en", name: "English", strings: [:])
    }
    func selected(_ id: String?) -> Localizer {
        guard let id else { return defaultUI }
        return languages.first { $0.id == id } ?? defaultUI
    }
    private struct File: Decodable { let name: String; let strings: [String: String] }

    init(directory: URL) {
        load(from: directory)
    }
    func addingFiles(in directory: URL) -> LanguageCatalog {
        var result = self
        result.load(from: directory)
        return result
    }
    private mutating func load(from directory: URL) {
        let flags: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(flags),
                                                                  options: [.skipsHiddenFiles])) ?? []
        var loaded: [Localizer] = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension.lowercased() == "json" {
            let id = file.deletingPathExtension().lastPathComponent
            guard id.range(of: #"^[a-zA-Z]{2,8}(-[a-zA-Z0-9]{1,8})*$"#, options: .regularExpression) != nil,
                  !(languages + loaded).contains(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }),
                  let info = try? file.resourceValues(forKeys: flags), info.isRegularFile == true, info.isSymbolicLink != true,
                  let size = info.fileSize, size <= 1_048_576,
                  let data = try? Data(contentsOf: file), let decoded = try? JSONDecoder().decode(File.self, from: data),
                  !decoded.strings.isEmpty else { skipped.append(file.lastPathComponent); continue }
            let name = decoded.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 64, name.rangeOfCharacter(from: .newlines) == nil else {
                skipped.append(file.lastPathComponent); continue
            }
            loaded.append(Localizer(id: id, name: name, strings: decoded.strings))
        }
        let reference = (languages + loaded).first { $0.id == "en" } ?? (languages + loaded).first
        for pack in loaded {
            guard let reference, pack.id != reference.id else { languages.append(pack); continue }
            var merged = reference.strings
            var incomplete = false
            for (key, original) in reference.strings {
                guard let value = pack.strings[key], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      Localizer.parameters(value) == Localizer.parameters(original) else { incomplete = true; continue }
                merged[key] = value
            }
            languages.append(Localizer(id: pack.id, name: pack.name, strings: merged, incomplete: incomplete))
        }
        languages.sort { a,b in
            if a.id == Self.defaultID || b.id == Self.defaultID { return a.id == Self.defaultID && a.id != b.id }
            return a.id < b.id
        }
    }
}
