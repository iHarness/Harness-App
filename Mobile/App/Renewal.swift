import SwiftUI
import BackgroundTasks
import UserNotifications

enum Renewals {
    static let taskID = "com.smokedevv.orbit.refresh"
    static var enabled: Bool { UserDefaults.standard.bool(forKey:"autoRefresh") }

    static func source(_ app: SignedApp) -> URL? {
        app.id == "orbit" ? Bundle.main.url(forResource:"Harness",withExtension:"seed") : LocalFiles.source(id:app.id)
    }

    static func renew(_ app: SignedApp, background: Bool, ports: [Int] = [], upgrade:Bool = false) async -> Int32 {
        guard AppPresence.visible(app.id) else { return 72 }
        guard let original = source(app) else { return 68 }
        var chosen = original
        if app.id == "orbit" && (upgrade || UserDefaults.standard.bool(forKey:"newVersions")) {
            do {
                if let next = try await PhoneRelease.download() { chosen = next }
                else if upgrade { return 71 }
            } catch { if upgrade { return 71 } }
        }
        let url = chosen
        let id = app.id == "orbit" ? Bundle.main.bundleIdentifier ?? "" : app.id
        guard !id.isEmpty else { return 67 }
        let result = await Task.detached { () -> Int32 in
            if background && url.path == Transfer.file.path {
                do { try Transfer.verifyAndSave() } catch { return 54 }
            }
            return PhoneBridge.shared.execute(url:url,ports:ports,spotify:!background && url.path == Transfer.file.path,
                                       expectedID:id,background:background)
        }.value
        return result == 0 && app.id != "orbit" ? verify(app) : result
    }

    static func verify(_ item: SignedApp) -> Int32 {
        guard let next = Library.load(Library.installed).first(where: { $0.id == item.id }) else { return 69 }
        return next.expiry > item.expiry ? 0 : 66
    }

    static var records: [SignedApp] {
        var list = Library.load(URL.documentsDirectory.appendingPathComponent("orbit-library.json"))
        for app in Library.load(Library.installed) where !list.contains(where: { $0.id == app.id && $0.expiry >= app.expiry }) {
            list.removeAll { $0.id == app.id }
            list.append(app)
        }
        list.removeAll { $0.id == "orbit" || $0.id == Bundle.main.bundleIdentifier }
        return list
    }

    static var apps: [SignedApp] {
        var list = records.filter { AppPresence.visible($0.id) }
        if let own = Library.orbit { list.append(own) }
        return list.sorted { $0.expiry < $1.expiry }
    }

    static func due(_ app: SignedApp) -> Date {
        let key = "due." + app.id
        let defaults = UserDefaults.standard
        if defaults.double(forKey:key+".expiry") != app.expiry || defaults.object(forKey:key) == nil {
            defaults.set(RenewalPlan.next(deadline:app.deadline,now:.now),forKey:key)
            defaults.set(app.expiry,forKey:key+".expiry")
        }
        return defaults.object(forKey:key) as? Date ?? .now
    }

    static func schedule() {
        guard enabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:taskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier:taskID)
        request.earliestBeginDate = apps.map(due).min() ?? Date.now.addingTimeInterval(7200)
        do { try BGTaskScheduler.shared.submit(request); UserDefaults.standard.set(false,forKey:"scheduleFailed") }
        catch { UserDefaults.standard.set(true,forKey:"scheduleFailed") }
    }

    static func refresh() async {
        guard enabled else { return }
        if await UIApplication.shared.isProtectedDataAvailable, !records.isEmpty {
            _ = await Task.detached { PhoneBridge.shared.execute(url:nil,ports:[],background:true,inventory:true) }.value
        }
        let pending = RenewalPlan.ordered(apps.filter { due($0) <= .now })
        for item in pending {
            UserDefaults.standard.set(Date.now.addingTimeInterval(7200),forKey:"due."+item.id)
        }
        schedule()
        for item in pending {
            guard enabled, !Task.isCancelled, await UIApplication.shared.isProtectedDataAvailable else { break }
            _ = await renew(item,background:true)
        }
        schedule()
        await reminders()
    }

    @MainActor static func reminders() async {
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("deadline.") }
        center.removePendingNotificationRequests(withIdentifiers:old)
        guard UserDefaults.standard.bool(forKey:"reminders") else { return }
        let now = Date.now
        let alerts = apps.flatMap { item in RenewalPlan.reminders(item,now:now).map { (item,$0) } }
        for (item,date) in alerts.sorted(by: { $0.1 < $1.1 }).prefix(60) {
            let content = UNMutableNotificationContent()
            content.title = tr("Пора обновить ") + item.name
            content.body = tr("Подпись действует до ") + DisplayDate.string(item.deadline) + tr(". Включи VPN и нажми «Обновить все» в Harness.")
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval:max(1,date.timeIntervalSinceNow),repeats:false)
            let request = UNNotificationRequest(identifier:"deadline."+item.id+"."+String(date.timeIntervalSince1970),content:content,trigger:trigger)
            try? await center.add(request)
        }
    }
}

struct RenewalSettings: View {
    @AppStorage("autoRefresh") private var auto = false
    @AppStorage("reminders") private var alerts = false
    @AppStorage("scheduleFailed") private var failed = false
    @State private var denied = false
    var body: some View {
        Section {
            Toggle(tr("Обновлять автоматически"),isOn:$auto).onChange(of:auto) { Renewals.schedule() }
            Toggle(tr("Напомнить за 48, 24 и 6 часов"),isOn:$alerts).onChange(of:alerts) {
                Task {
                    if alerts {
                        let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
                        denied = granted != true
                        if denied { alerts = false }
                    }
                    await Renewals.reminders()
                }
            }
            if denied || (failed && auto) {
                Link(denied ? tr("Разрешить уведомления") : tr("Проверить фоновое обновление"),destination:URL(string:UIApplication.openSettingsURLString)!)
            }
        } header: { Text(tr("Подпись приложений")) }
        footer: { Text(tr("Раз в 3 дня Harness попробует продлить подпись. Нужны интернет, VPN и доступ к ключам на разблокированном iPhone. Время запуска выбирает iOS. Если пришло напоминание, нажми «Обновить все».")) }
    }
}
