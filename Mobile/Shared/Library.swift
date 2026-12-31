import Foundation

struct SignedApp: Codable, Identifiable {
    let id: String
    let name: String
    var icon: Data? = nil
    let expiry: Double
    var deadline: Date { Date(timeIntervalSince1970: expiry) }
}

enum Library {
    static func search(_ apps:[SignedApp],query:String) -> [SignedApp] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return term.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }
    static var installed: URL { URL.applicationSupportDirectory.appendingPathComponent("phone-installed.json") }
    static let profile = readProfile(Bundle.main.bundleURL)
    static func readProfile(_ dir: URL) -> [String:Any] {
        let url = dir.appendingPathComponent("embedded.mobileprovision")
        guard
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let value = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil)
        else { return [:] }
        return value as? [String: Any] ?? [:]
    }

    static var orbit: SignedApp? {
        guard let date = profile["ExpirationDate"] as? Date else { return nil }
        return SignedApp(id: "orbit", name: "Harness", expiry: date.timeIntervalSince1970)
    }

    static var shared: URL? {
        let entitlements = profile["Entitlements"] as? [String: Any]
        let groups = entitlements?["com.apple.security.application-groups"] as? [String] ?? []
        guard let group = groups.first(where: { $0.hasPrefix("group.com.smokedevv.orbit") }) else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("library.json")
    }

    static func load(_ url: URL?) -> [SignedApp] {
        guard let url, let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([SignedApp].self, from: data) else { return [] }
        return items.sorted { $0.expiry < $1.expiry }
    }
}

enum Remaining {
    static func display(_ interval: TimeInterval, language:String = AppLanguage.current) -> String {
        let seconds = Int(ceil(interval))
        guard seconds > 0 else { return tr("Истёк",language:language) }
        if interval > 86400 {
            let days = Int(ceil(interval / 86400))
            if language == "en" { return "\(days) days" }
            if language == "uk" {
                let unit = (11...14).contains(days % 100) ? "днів" :
                    days % 10 == 1 ? "день" : (2...4).contains(days % 10) ? "дні" : "днів"
                return "\(days) \(unit)"
            }
            let word = (11...14).contains(days % 100) ? "дней" :
                days % 10 == 1 ? "день" : (2...4).contains(days % 10) ? "дня" : "дней"
            return "\(days) \(word)"
        }
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}


enum InstallationDevice {
    // Avoid guessing from a list of devices on family or developer accounts.
    static func verified(pair: Data, profile: [String:Any]) -> String {
        guard let record = try? PropertyListSerialization.propertyList(from: pair, format:nil) as? [String:Any],
              let id = record["UDID"] as? String, !id.isEmpty, !id.utf8.contains(0),
              let devices = profile["ProvisionedDevices"] as? [String],
              devices.contains(id) else { return "" }
        return id
    }
}

enum RenewalPlan {
    static func ordered(_ items: [SignedApp]) -> [SignedApp] {
        items.filter { $0.id != "orbit" }.sorted { $0.expiry < $1.expiry }
            + items.filter { $0.id == "orbit" }.prefix(1)
    }
    static func reminders(_ app: SignedApp, now: Date) -> [Date] {
        let dates = [48,24,6].map { app.deadline.addingTimeInterval(-Double($0)*3600) }.filter { $0 > now }
        if dates.isEmpty, app.deadline > now.addingTimeInterval(60) {
            // Keep the same request time on repeated launches.
            return [3600,900,300,60].map { app.deadline.addingTimeInterval(-Double($0)) }
                .filter { $0 > now }.prefix(1).map { $0 }
        }
        return dates
    }
    static func retry(deadline: Date, now: Date) -> Date {
        let left = deadline.timeIntervalSince(now)
        return now.addingTimeInterval(left <= 0 ? 7200 : min(7200,max(60,left / 3)))
    }
    static func remaining(_ items:[SignedApp], completed:Set<String>) -> [SignedApp] {
        ordered(items.filter { !completed.contains($0.id) })
    }
    static func pending(_ items:[SignedApp], now:Date, due:(SignedApp)->Date) -> [SignedApp] {
        ordered(items.filter { due($0) <= now })
    }
    static func confirmed(oldExpiry:Double, oldBuild:Int, current:SignedApp?, build:Int) -> Bool {
        guard let current else { return false }
        return outcome(oldExpiry:oldExpiry,oldBuild:oldBuild,current:current,build:build) != .unconfirmed
    }
    static func next(deadline: Date, now: Date) -> Date {
        max(now.addingTimeInterval(60), deadline.addingTimeInterval(-48*3600))
    }
}

enum DisplayDate {
    static func string(_ date: Date, time: Bool = true, language: String = AppLanguage.current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:language.hasPrefix("uk") ? "uk_UA" : language.hasPrefix("en") ? "en_GB" : "ru_RU")
        formatter.dateFormat = time ? "d MMMM yyyy · HH:mm" : "d MMMM yyyy"
        return formatter.string(from:date)
    }
}

// An absent app may still appear in either cache. Only a successful device
// lookup may update presence. Never infer deletion from timeout or icon failure.
enum AppPresence {
    static func visible(_ id: String, defaults: UserDefaults = .standard) -> Bool {
        id == "orbit" || (!defaults.bool(forKey:"absent."+id) && !defaults.bool(forKey:"hidden."+id))
    }

    static func remove(_ id:String, manual:Bool, defaults:UserDefaults = .standard) {
        guard !id.isEmpty, id != "orbit", id != Bundle.main.bundleIdentifier else { return }
        defaults.set(true,forKey:(manual ? "hidden." : "absent.")+id)
        defaults.removeObject(forKey:"due."+id)
        defaults.removeObject(forKey:"due."+id+".expiry")
    }

    static func restored(_ id:String, defaults:UserDefaults = .standard) {
        defaults.removeObject(forKey:"imported."+id)
        defaults.removeObject(forKey:"absent."+id)
        defaults.removeObject(forKey:"hidden."+id)
    }

    static func apply(_ result:[[String]], own:String, defaults:UserDefaults = .standard) -> Bool {
        guard result.count == 2, !own.isEmpty, result[0].first == own,
              result[1].contains(own) else { return false }
        let present = Set(result[1])
        for id in result[0].dropFirst() where id != own {
            if defaults.bool(forKey:"imported."+id) { continue }
            if present.contains(id) {
                defaults.removeObject(forKey:"absent."+id)
            } else {
                remove(id,manual:false,defaults:defaults)
            }
        }
        return true
    }
}

extension RenewalPlan {
    enum Hold: String { case offline, battery, locked }
    static func hold(deadline:Date, now:Date, online:Bool, unlocked:Bool, low:Bool, charging:Bool) -> Hold? {
        if !unlocked { return .locked }
        if !online { return .offline }
        if low && !charging && deadline.timeIntervalSince(now) > 6*3600 { return .battery }
        return nil
    }
    static func outcome(oldExpiry:Double, oldBuild:Int, current:SignedApp, build:Int) -> RenewalEvent.Kind {
        guard oldBuild > 0, build >= oldBuild, current.expiry >= oldExpiry else { return .unconfirmed }
        if build > oldBuild { return current.expiry > oldExpiry ? .both : .version }
        return current.expiry > oldExpiry ? .signature : .unconfirmed
    }
}

// Only fixed categories, times and status numbers. No filenames, IDs or server messages.
struct RenewalEvent: Codable {
    enum Kind: String, Codable {
        case signature, version, both, unconfirmed, pending, failed, offline, battery, locked, missing, schedule
    }
    let time:Date
    let kind:Kind
    let own:Bool
    let background:Bool
    let code:Int32

    static func adding(_ event:Self, to data:Data) -> Data? {
        var rows = (try? JSONDecoder().decode([Self].self,from:data)) ?? []
        if let first = rows.first, first.kind == event.kind, first.background == event.background,
           first.own == event.own, [.offline,.battery,.locked,.schedule].contains(event.kind),
           event.time.timeIntervalSince(first.time) < 3600 { return data }
        rows.insert(event,at:0)
        return try? JSONEncoder().encode(Array(rows.prefix(30)))
    }
}
