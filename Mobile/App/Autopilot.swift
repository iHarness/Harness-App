import Network
import SwiftUI
import UserNotifications

@MainActor final class Autopilot {
    static let shared = Autopilot()
    private let monitor = NWPathMonitor()
    private var online:Bool?
    private let defaults = UserDefaults.standard
    private var running = false

    private init() {
        monitor.pathUpdateHandler = { path in
            let connected = path.status == .satisfied
            Task { @MainActor in
                self.online = connected
                if connected { self.wake(.offline) }
            }
        }
        monitor.start(queue:DispatchQueue(label:"harness.path"))
        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(forName:UIDevice.batteryStateDidChangeNotification,object:nil,queue:.main) { _ in
            Task { @MainActor in self.checkPower() }
        }
        NotificationCenter.default.addObserver(forName:UIApplication.protectedDataDidBecomeAvailableNotification,object:nil,queue:.main) { _ in
            Task { @MainActor in self.wake(.locked) }
        }
    }

    private var charging:Bool {
        let state = UIDevice.current.batteryState
        return state == .charging || state == .full
    }
    func checkPower() {
        if UIApplication.shared.isProtectedDataAvailable { wake(.locked) }
        if charging { wake(.battery) }
    }
    // Only resubmit work to iOS. A network change must never replace an app
    // while the user is completing a foreground operation.
    private func wake(_ reason:RenewalPlan.Hold) {
        guard Renewals.enabled, defaults.string(forKey:"refreshHold") == reason.rawValue else { return }
        defaults.removeObject(forKey:"refreshHold")
        for app in Renewals.automaticApps where app.deadline.timeIntervalSinceNow <= 48*3600 {
            defaults.set(Date.now,forKey:"due."+app.id)
        }
        Renewals.schedule()
    }

    func run() async {
        guard Renewals.enabled, !running else { return }
        running = true
        defer { running = false }
        let pending = RenewalPlan.pending(Renewals.automaticApps,now:.now,due:Renewals.due)
        guard let first = pending.map(\.deadline).min() else { Renewals.schedule(); return }
        defaults.removeObject(forKey:"refreshHold")
        for item in pending {
            defaults.set(RenewalPlan.retry(deadline:item.deadline,now:.now),forKey:"due."+item.id)
        }
        Renewals.schedule()
        for _ in 0..<10 where online == nil && !Task.isCancelled {
            try? await Task.sleep(for:.milliseconds(100))
        }
        guard !Task.isCancelled, Renewals.enabled else { return }
        let level = UIDevice.current.batteryLevel
        if let reason = RenewalPlan.hold(deadline:first,now:.now,online:online != false,
            unlocked:UIApplication.shared.isProtectedDataAvailable,
            low:ProcessInfo.processInfo.isLowPowerModeEnabled || (level >= 0 && level < 0.2),charging:charging) {
            defaults.set(reason.rawValue,forKey:"refreshHold")
            let kind:RenewalEvent.Kind = reason == .offline ? .offline : reason == .locked ? .locked : .battery
            Renewals.log(kind,background:true)
            if first.timeIntervalSinceNow <= 6*3600 { await warn(kind) }
            return
        }
        Renewals.begin(pending.count)
        if pending.contains(where:{ $0.id != "orbit" }) {
            _ = await Task.detached { PhoneBridge.shared.execute(url:nil,ports:[],background:true,inventory:true) }.value
        }
        for item in pending {
            guard Renewals.enabled, !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable else { break }
            guard AppPresence.visible(item.id) else { continue }
            let status = await Renewals.attempt(item,background:true)
            if status != 0 && status != 72 {
                if online == false { defaults.set("offline",forKey:"refreshHold") }
                if status != 66 || item.deadline.timeIntervalSinceNow <= 6*3600 {
                    await warn(status == 68 ? .missing : online == false ? .offline : .failed)
                }
            }
            Renewals.schedule()
            await Renewals.reminders()
            Renewals.publishLibrary()
        }
        Renewals.schedule()
    }

    private func warn(_ kind:RenewalEvent.Kind) async {
        guard defaults.bool(forKey:"reminders"), Renewals.enabled,
              Date.now.timeIntervalSince1970 - defaults.double(forKey:"lastActionAlert") >= 6*3600 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Harness"
        content.body = kind.title + ". " + AppLanguage.choose("Открой Harness и проверь сроки.","Відкрий Harness і перевір терміни.","Open Harness and check expiry dates.")
        content.sound = .default
        do {
            try await UNUserNotificationCenter.current().add(.init(identifier:"refresh.action",content:content,trigger:nil))
            defaults.set(Date.now.timeIntervalSince1970,forKey:"lastActionAlert")
        } catch { return }
    }
}

extension RenewalEvent.Kind {
    var title:String {
        switch self {
        case .signature: return AppLanguage.choose("Подпись продлена","Підпис поновлено","Signature renewed")
        case .version: return AppLanguage.choose("Новая версия, срок прежний","Нова версія, термін той самий","New version, same expiry")
        case .both: return AppLanguage.choose("Новая версия и новая подпись","Нова версія й новий підпис","New version and renewed signature")
        case .pending: return AppLanguage.choose("Проверим при следующем запуске","Перевіримо під час наступного запуску","Checking on next launch")
        case .unconfirmed: return AppLanguage.choose("Изменений не обнаружено","Змін не виявлено","No change detected")
        case .failed: return AppLanguage.choose("Не удалось обновить","Не вдалося оновити","Refresh failed")
        case .offline: return AppLanguage.choose("Ждём интернет","Чекаємо на інтернет","Waiting for internet")
        case .locked: return AppLanguage.choose("Разблокируй iPhone","Розблокуй iPhone","Unlock your iPhone")
        case .battery: return AppLanguage.choose("Экономим заряд","Заощаджуємо заряд","Saving battery")
        case .missing: return AppLanguage.choose("Выбери исходный IPA","Вибери початковий IPA","Choose the original IPA")
        case .schedule: return AppLanguage.choose("Проверь фоновое обновление","Перевір фонове оновлення","Check Background App Refresh")
        }
    }
}

struct RenewalHistory:View {
    @AppStorage("renewalHistory") private var data = Data()
    var body:some View {
        let rows = (try? JSONDecoder().decode([RenewalEvent].self,from:data)) ?? []
        if !rows.isEmpty {
            NavigationLink(AppLanguage.choose("История","Історія","History")) {
                List {
                    ForEach(rows.indices,id:\.self) { index in
                        let row = rows[index]
                        VStack(alignment:.leading,spacing:5) {
                            Text((row.own ? "Harness · " : "") + row.kind.title).font(.headline)
                            Text(DisplayDate.string(row.time) + " · " + (row.background ? AppLanguage.choose("В фоне","У фоні","Background") : AppLanguage.choose("Вручную","Вручну","Manual")) + (row.code == 0 ? "" : " · #"+String(row.code)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.navigationTitle(AppLanguage.choose("История","Історія","History"))
            }
        }
    }
}
