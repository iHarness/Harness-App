import Foundation

@main
struct LibraryTests {
    static func main() throws {
        let sample = [SignedApp(id:"a",name:"Мапи",expiry:10), SignedApp(id:"b",name:"Maps",expiry:20)]
        precondition(Library.search(sample,query:"  ").count == 2)
        precondition(Library.search(sample,query:" МАП ").first?.id == "a")
        precondition(Library.search(sample,query:"maps").first?.id == "b")
        precondition(Library.search(sample,query:"unknown").isEmpty)
        precondition(DownloadPolicy.total("bytes 5-9/10",offset:5,previous:10) == 10)
        precondition(DownloadPolicy.total("bytes 0-9/10",offset:5,previous:10) == nil)
        precondition(DownloadPolicy.total("bytes 5-9/10",offset:5,previous:11) == nil)
        let firstURL = "https://example.org/app.ipa?build=2"
        let batch = firstURL+"\nhttps://example.org/b.ipa\nhttps://example.org/c.ipa"
        precondition(DownloadPolicy.links(batch)?.count == 3)
        precondition(DownloadPolicy.links(batch+"\nhttps://example.org/d.ipa") == nil)
        precondition(DownloadPolicy.links(firstURL+"\n"+firstURL) == nil)
        for invalid in ["http://example.org/x", "file:///tmp/test", "https://user:pass@example.org/", "", "https://"] {
            precondition(DownloadPolicy.source(invalid) == nil)
        }
        let system = OperatingSystemVersion(majorVersion:17,minorVersion:4,patchVersion:0)
        precondition(DownloadPolicy.compatible("17.4",system:system) == true)
        precondition(DownloadPolicy.compatible("17.4.1",system:system) == false)
        precondition(DownloadPolicy.compatible("17.10",system:system) == false)
        precondition(DownloadPolicy.compatible("17..1",system:system) == nil)
        precondition(DownloadPolicy.compatible(nil,system:system) == nil)
        precondition(DownloadPolicy.freeEstimate(personal:true,installed:["own","other"]) == 1)
        precondition(DownloadPolicy.freeEstimate(personal:false,installed:["own"]) == nil)
        precondition(DownloadPolicy.freeEstimate(personal:true,installed:["own","a","b","c"]) == 0)
        print("IPA URL batches, iOS requirements and slot estimates passed")
        let record = try PropertyListSerialization.data(fromPropertyList:["UDID":"deviceA"],format:.binary,options:0)
        precondition(InstallationDevice.verified(pair:record,profile:["ProvisionedDevices":["deviceB","deviceA"]]) == "deviceA")
        precondition(InstallationDevice.verified(pair:record,profile:["ProvisionedDevices":["deviceB"]]).isEmpty)
        precondition(InstallationDevice.verified(pair:Data(),profile:[:]).isEmpty)
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let known = ["self","deleted","kept"]
        prefs.set("ipa",forKey:"source.deleted")
        prefs.set(Date(),forKey:"due.deleted")
        precondition(!AppPresence.apply([known,[]],own:"self",defaults:prefs))
        precondition(AppPresence.visible("deleted",defaults:prefs))
        precondition(AppPresence.apply([known,["self","kept"]],own:"self",defaults:prefs))
        precondition(!AppPresence.visible("deleted",defaults:prefs))
        precondition(AppPresence.visible("kept",defaults:prefs))
        precondition(prefs.string(forKey:"source.deleted") == "ipa" && prefs.object(forKey:"due.deleted") == nil)
        AppPresence.remove("kept",manual:true,defaults:prefs)
        precondition(AppPresence.apply([known,known],own:"self",defaults:prefs))
        precondition(!AppPresence.visible("kept",defaults:prefs) && AppPresence.visible("deleted",defaults:prefs))
        AppPresence.restored("kept",defaults:prefs)
        precondition(AppPresence.visible("kept",defaults:prefs))
        AppPresence.remove("orbit",manual:true,defaults:prefs)
        precondition(AppPresence.visible("orbit",defaults:prefs))
        let january = Date(timeIntervalSince1970: 432000)
        precondition(DisplayDate.string(january,language:"uk-UA").contains("січня"))
        precondition(DisplayDate.string(january,language:"ru-RU").contains("января"))
        precondition(DisplayDate.string(january,language:"en-US").contains("January"))
        precondition(AppLanguage.resolve("system",preferred:["uk-UA"]) == "uk")
        precondition(AppLanguage.resolve("ru",preferred:["en"]) == "ru")
        precondition(Remaining.display(604800,language:"en") == "7 days")
        precondition(Remaining.display(345600,language:"uk") == "4 дні")
        precondition(Remaining.display(12*86400,language:"uk") == "12 днів")
        precondition(tr("Обновить",language:"uk") == "Оновити")
        precondition(tr("Обновить",language:"en") == "Refresh")
        let samples: [(TimeInterval, String)] = [
            (604800, "7 дней"), (604630, "7 дней"), (345600, "4 дня"),
            (86400.01, "2 дня"), (86400, "24:00:00"), (86399, "23:59:59"),
            (1, "00:00:01"), (0, "Истёк"), (-1, "Истёк")
        ]
        for (input, expected) in samples {
            precondition(Remaining.display(input,language:"ru") == expected, "Unexpected countdown at \(input)")
        }
        let bytes = Data("""
        [{"id":"old","name":"Legacy","expiry":200},
         {"id":"new","name":"Icon","expiry":100,"icon":"iVBORw0KGgo="}]
        """.utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try bytes.write(to: url)
        let items = Library.load(url)
        let own = SignedApp(id:"orbit",name:"Harness",expiry:300000)
        precondition(RenewalPlan.ordered([own]+items).map(\.id) == ["new","old","orbit"])
        precondition(RenewalPlan.reminders(own,now:own.deadline.addingTimeInterval(-86400)).count == 1)
        precondition(RenewalPlan.next(deadline:own.deadline,now:Date(timeIntervalSince1970:0)).timeIntervalSince1970 == 127200)
        let retryBatch = RenewalPlan.remaining([own]+items,completed:["new"])
        precondition(retryBatch.map(\.id) == ["old","orbit"])
        precondition(RenewalPlan.remaining(retryBatch,completed:["old","orbit"]).isEmpty)
        let tick = own.deadline
        precondition(RenewalPlan.next(deadline:tick.addingTimeInterval(365*86400),now:tick) == tick.addingTimeInterval(363*86400))
        precondition(RenewalPlan.next(deadline:tick,now:tick) == tick.addingTimeInterval(60))
        precondition(RenewalPlan.reminders(own,now:tick).isEmpty)
        precondition(RenewalPlan.reminders(own,now:tick.addingTimeInterval(-1800)) == [tick.addingTimeInterval(-900)])
        precondition(RenewalPlan.retry(deadline:tick.addingTimeInterval(900),now:tick) == tick.addingTimeInterval(300))
        precondition(RenewalPlan.retry(deadline:tick,now:tick) == tick.addingTimeInterval(7200))
        let late = RenewalPlan.pending([own]+items, now:tick) { $0.id == "new" ? tick.addingTimeInterval(1) : tick.addingTimeInterval(-1) }
        precondition(late.map(\.id) == ["old","orbit"])
        let soon = tick.addingTimeInterval(6*3600)
        let later = soon.addingTimeInterval(1)
        precondition(RenewalPlan.hold(deadline:soon,now:tick,online:true,unlocked:true,low:true,charging:false) == nil)
        precondition(RenewalPlan.hold(deadline:later,now:tick,online:true,unlocked:true,low:true,charging:false) == .battery)
        precondition(RenewalPlan.hold(deadline:later,now:tick,online:true,unlocked:true,low:true,charging:true) == nil)
        precondition(RenewalPlan.hold(deadline:soon,now:tick,online:false,unlocked:true,low:false,charging:true) == .offline)
        precondition(RenewalPlan.hold(deadline:soon,now:tick,online:true,unlocked:false,low:false,charging:true) == .locked)
        for (old,build,kind) in [(own.expiry,59,RenewalEvent.Kind.version),(own.expiry-1,59,.both),(own.expiry-1,58,.signature),(own.expiry,58,.unconfirmed),(own.expiry+1,59,.unconfirmed)] {
            precondition(RenewalPlan.outcome(oldExpiry:old,oldBuild:58,current:own,build:build) == kind)
        }
        var historyData = Data()
        for i in 0...35 {
            historyData = RenewalEvent.adding(.init(time:tick,kind:.failed,own:false,background:true,code:Int32(i)),to:historyData)!
        }
        let events = try! JSONDecoder().decode([RenewalEvent].self,from:historyData)
        precondition(events.count == 30 && events.first?.code == 35 && events.last?.code == 6)
        for lang in ["uk","ru","en"] {
            let message = AppLanguage.signInRefused(language:lang)
            precondition(message.contains("−20970") && !message.contains("ПК") && !message.contains(" PC"))
        }
        print("Autopilot conditions, self-update outcomes and bounded history passed")
        precondition(!RenewalPlan.confirmed(oldExpiry:own.expiry,oldBuild:49,current:own,build:49))
        precondition(RenewalPlan.confirmed(oldExpiry:own.expiry,oldBuild:48,current:own,build:49))
        precondition(items.count == 2 && items[0].id == "new" && items[1].icon == nil)
        precondition(items[0].icon == Data([137,80,78,71,13,10,26,10]))
        print("Countdown and icon decoding passed")
    }
}
