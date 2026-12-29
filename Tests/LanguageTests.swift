import Foundation

extension Suite {
    mutating func localization() throws {
        let catalog = LanguageCatalog.bundled
        let zh = catalog.selected("zh-Hans"), en = catalog.selected("en")
        try expect(catalog.skipped.isEmpty && zh.id == "zh-Hans" && en.id == "en", "discover bundled languages")
        try expect(catalog.selected(nil) == zh && catalog.selected("missing") == zh, "preserve existing default")
        try expect(en("language.title") == "Language" && zh("language.title") == "语言", "language names localized")
        try expect(zh("app.name") == "NightRelay" && en("app.name") == zh("app.name"), "consistent app name")
        try expect(en.render(.legacy("本轮续跑结束，夜航已释放会话。可回 Codex 点「重试」")) == en("log.released"),
                   "translate release records saved before the rename")
        try expect(zh.render(.legacy("另一个夜航实例正在运行")) == zh("error.instance"), "legacy instance message")
        try expect(!en.incomplete && !zh.incomplete, "both built-in languages complete")
        for code in ["en","zh-Hans"] {
            let file = LanguageCatalog.bundledDirectory.appendingPathComponent(code + ".json")
            let json = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as! JSON
            let raw = json["strings"] as! [String:String]
            try expect(raw == catalog.selected(code).strings && raw.keys == en.strings.keys,
                       "same translations and placeholders for \(code)")
            try expect(raw.values.allSatisfy { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty },
                       "no empty translations for \(code)")
        }
        let later = Calendar.current.date(byAdding:.day,value:1,to:now)!
        try expect(en.time(later,relativeTo:now).contains("tomorrow") &&
                   zh.time(later,relativeTo:now).contains("明天"), "localized dates")
        try quotaTimes(zh: zh, en: en)
        try expect(Phase.quota.label(en) == "Limit reached" && Phase.complete.label(zh) == "已结束", "phase labels")
        try expect(en.render(.legacy("已开启 24 小时守候")) == "Started monitoring for 24 hours", "old records translate")
        try expect(en.render(.legacy("未发送 · Codex 无法接管此会话")) == "Not sent · Codex could not take over this chat",
                   "nested legacy error")
        try expect(en.render(.legacy("原始外部信息")) == "原始外部信息", "unknown historical text untouched")
        var plan = startedArray(codexSession)
        let job = plan.reserve(plan.watches[codexSession.id]!, inventory:inv(codexSession), quota:allowance(), now:now)!
        plan.finish(job,.notSent("error.codexBusy"),now:now)
        let serialized = try JSONEncoder().encode(plan)
        let restored = try JSONDecoder().decode(Ledger.self, from:serialized)
        let record = restored.log[0]
        try expect(record.displayTitle(en) == "Not sent · Codex is using this chat" &&
                   record.displayTitle(zh) == "未发送 · Codex 正在占用此会话", "saved records render in either language")
        let gate = restored.gate(restored.watches[codexSession.id]!,inventory:inv(codexSession),quota:allowance(),now:now)
        try expect(en.render(gate.text).contains("Next check") && zh.render(gate.text).contains("复查"), "dynamic retry messages")
        let legacy = try JSONSerialization.jsonObject(with:serialized) as! JSON
        try expect((legacy["log"] as? [JSON])?.first?["title"] as? String == record.displayTitle(zh) &&
                   (legacy["watches"] as? [String:JSON])?[codexSession.id]?["lastProblem"] as? String == "Codex 正在占用此会话",
                   "legacy sidecar can still read string fields")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("NightRelayPacks-\(UUID())")
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temp) }
        func write(_ filename:String, _ body:String) throws {
            try Data(body.utf8).write(to:temp.appendingPathComponent(filename))
        }
        let valid = """
        {"name":"Français","strings":{
          "settings.title":"Réglages", "status.checked":"vérifié à {when}", "app.name":" ",
          "gate.retry":"{time} · {reason}", "usage.remaining":"{window} % %@","arbitrary":"ignore"
        }}
        """
        try write("fr-CA.json", valid)
        try write("bad file.json", valid)
        try write("es.json", "{oops")
        try write("en.JSON", valid)
        try write("en.json.example", valid)
        try write("ko.json", #"{"name":"","strings":{"settings.title":"missing name"}}"#)
        try FileManager.default.createSymbolicLink(at:temp.appendingPathComponent("it.json"),
                                                  withDestinationURL:temp.appendingPathComponent("fr-CA.json"))
        let expanded = catalog.addingFiles(in:temp)
        try expect(expanded.languages.count == catalog.languages.count + 1 && expanded.skipped.count == 5,
                   "ignore bad names, malformed JSON, duplicates, empty names and symlinks")
        let fr = expanded.selected("fr-CA")
        try expect(fr.name == "Français" && fr("settings.title") == "Réglages" && fr.incomplete, "install a partial language with one file")
        try expect(fr("status.checked", ["time":"10:00"]) == "Sessions checked at 10:00" &&
                   fr("app.name") == en("app.name") && fr("common.save") == en("common.save"), "invalid or missing entry fallback")
        try expect(fr("gate.retry", ["reason":"{time}","time":"22:00"]) == "22:00 · {time}" &&
                   fr("usage.remaining", ["window":"5h"]) == "5h % %@", "reordered placeholders, no injected formatting")
        try expect(expanded.selected("en") == en && fr.strings["arbitrary"] == nil, "bundled texts protected and unknown keys ignored")
        try write("fr-CA.json", valid.replacingOccurrences(of:"Réglages", with:"Paramètres"))
        try expect(catalog.addingFiles(in:temp).selected("fr-CA")("settings.title") == "Paramètres", "replace an existing translation")
        try FileManager.default.removeItem(at:temp.appendingPathComponent("fr-CA.json"))
        try expect(catalog.addingFiles(in:temp).selected("fr-CA") == zh, "deleting a selected external language is safe")
    }

    private mutating func quotaTimes(zh: Localizer, en: Localizer) throws {
        let calendar = Calendar.current
        let checked = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 9, minute: 26))!
        let short = calendar.date(byAdding: .hour, value: 5, to: checked)!
        let week = calendar.date(byAdding: .day, value: 7, to: checked)!
        let midnight = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: checked)!)
        try expect(zh.quotaRefresh(checked, relativeTo: checked) == "上次刷新 09:26" &&
                   en.quotaRefresh(checked, relativeTo: checked) == "Updated 09:26", "service check time")
        try expect(zh.quotaReset(short, relativeTo: checked) == "14:26 重置" &&
                   en.quotaReset(short, relativeTo: checked) == "Reset 14:26", "same-day short window")
        try expect(zh.quotaReset(week, relativeTo: checked) == "1/5 09:26 重置" &&
                   en.quotaReset(week, relativeTo: checked) == "Reset 1/5 09:26", "weekly window across New Year")
        try expect(zh.quotaReset(midnight, relativeTo: checked) == "12/30 00:00 重置" &&
                   en.quotaRefresh(checked, relativeTo: midnight) == "Updated 12/29 09:26", "local day boundary")
        try expect(zh.quotaReset(nil, relativeTo: checked) == "重置时间未知" &&
                   en.quotaReset(nil, relativeTo: checked) == "Reset unknown", "missing reset time")
        try expect(zh.quotaReset(short, relativeTo: short) == "待更新" &&
                   en.quotaReset(short, relativeTo: week) == "Update pending", "elapsed reset awaits new quota")
    }
}
