import WidgetKit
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
        if app.id == "orbit" {
            defaults.set(build,forKey:"previousBuild")
            defaults.set(background,forKey:"previousBackground")
            defaults.set(defaults.double(forKey:"lastAttempt"),forKey:"selfAttempt")
            defaults.set(app.expiry,forKey:"previousExpiry")
            log(.pending,own:true,background:background)
        }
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

    private static let defaults = UserDefaults.standard
    private static var build: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    static func due(_ app: SignedApp) -> Date {
        let key = "due." + app.id
        if defaults.double(forKey:key+".expiry") != app.expiry || defaults.object(forKey:key) == nil || !defaults.bool(forKey:key+".v49") {
            defaults.set(RenewalPlan.next(deadline:app.deadline,now:.now),forKey:key)
            defaults.set(app.expiry,forKey:key+".expiry")
            defaults.set(true,forKey:key+".v49")
        }
        return defaults.object(forKey:key) as? Date ?? .now
    }

    static var automaticApps:[SignedApp] { apps.filter { !defaults.bool(forKey:"imported."+$0.id) } }

    static func schedule() {
        guard enabled, let date = automaticApps.map(due).min() else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:taskID)
            defaults.removeObject(forKey:"nextAttempt")
            defaults.removeObject(forKey:"refreshHold")
            defaults.set(false,forKey:"scheduleFailed")
            return
        }
        let request = BGAppRefreshTaskRequest(identifier:taskID)
        request.earliestBeginDate = date
        do {
            try BGTaskScheduler.shared.submit(request)
            defaults.set(date.timeIntervalSince1970,forKey:"nextAttempt")
            defaults.set(false,forKey:"scheduleFailed")
        } catch {
            defaults.set(true,forKey:"scheduleFailed")
            log(.schedule,background:true)
        }
    }

    private static let historyLock = NSLock()
    static func log(_ kind:RenewalEvent.Kind, own:Bool = false, background:Bool, code:Int32 = 0) {
        historyLock.lock()
        defer { historyLock.unlock() }
        let event = RenewalEvent(time:.now,kind:kind,own:own,background:background,code:code)
        if let data = RenewalEvent.adding(event,to:defaults.data(forKey:"renewalHistory") ?? Data()) {
            defaults.set(data,forKey:"renewalHistory")
        }
    }

    // A self-install may terminate the process before the bridge returns.
    static func reconcile() {
        guard defaults.object(forKey:"previousExpiry") != nil, let own = Library.orbit else { return }
        let result = RenewalPlan.outcome(oldExpiry:defaults.double(forKey:"previousExpiry"),
            oldBuild:defaults.integer(forKey:"previousBuild"),current:own,build:build)
        if result != .unconfirmed && (defaults.object(forKey:"selfAttempt") == nil ||
           defaults.double(forKey:"selfAttempt") == defaults.double(forKey:"lastAttempt")) {
            defaults.set(defaults.integer(forKey:"renewedCount")+1,forKey:"renewedCount")
        }
        log(result,own:true,background:defaults.bool(forKey:"previousBackground"))
        defaults.removeObject(forKey:"previousExpiry")
    }

    static func begin(_ count:Int) {
        defaults.set(0,forKey:"renewedCount")
        defaults.set(count,forKey:"attemptCount")
        defaults.set(Date.now.timeIntervalSince1970,forKey:"lastAttempt")
    }

    static func record(_ item:SignedApp, status:Int32, background:Bool) {
        if status == 72 { return }
        if item.id == "orbit" {
            if status == 0 { return }
            defaults.removeObject(forKey:"previousExpiry")
        } else if status == 0 {
            defaults.set(defaults.integer(forKey:"renewedCount")+1,forKey:"renewedCount")
        }
        let kind:RenewalEvent.Kind = status == 0 ? .signature : status == 68 ? .missing : status == 66 ? .unconfirmed : .failed
        log(kind,own:item.id == "orbit",background:background,code:status)
    }

    static func attempt(_ item:SignedApp, background:Bool, ports:[Int] = [], upgrade:Bool = false) async -> Int32 {
        let status = await renew(item,background:background,ports:ports,upgrade:upgrade)
        record(item,status:status,background:background)
        return status
    }

    @MainActor static func publishLibrary() {
        guard let shared = Library.shared, let data = try? JSONEncoder().encode(automaticApps) else { return }
        do { try data.write(to:shared,options:.atomic); WidgetCenter.shared.reloadAllTimelines() }
        catch { return }
    }

    @MainActor static func reminders() async {
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("deadline.") }
        center.removePendingNotificationRequests(withIdentifiers:old)
        guard UserDefaults.standard.bool(forKey:"reminders") else { return }
        let now = Date.now
        let alerts = automaticApps.flatMap { item in RenewalPlan.reminders(item,now:now).map { (item,$0) } }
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
    @AppStorage("nextAttempt") private var next = 0.0
    @AppStorage("lastAttempt") private var last = 0.0
    @AppStorage("attemptCount") private var count = 0
    @AppStorage("renewedCount") private var successes = 0
    @AppStorage("previousExpiry") private var awaiting = 0.0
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
            RenewalHistory()
            if awaiting > 0 {
                Text("Harness · " + RenewalEvent.Kind.pending.title).font(.footnote)
            } else if last > 0 {
                VStack(alignment:.leading,spacing:4) {
                    Text(AppLanguage.choose("Обновлено","Поновлено","Renewed") + " · " + String(successes) + "/" + String(count))
                    Text(DisplayDate.string(Date(timeIntervalSince1970:last))).font(.caption).foregroundStyle(.secondary)
                    if successes < count {
                        Text(AppLanguage.choose("Проверь даты в списке и обнови остальные вручную.","Перевір дати у списку й понови решту вручну.","Check the dates and refresh remaining apps manually.")).font(.footnote)
                    }
                }
            }
            if auto && !failed && next > 0 {
                let date = Date(timeIntervalSince1970:next)
                Text(date < .now ? AppLanguage.choose("Ждём запуска от iOS","Чекаємо запуску від iOS","Waiting for iOS") : AppLanguage.choose("Не раньше ","Не раніше ","Earliest attempt · ") + DisplayDate.string(date)).font(.footnote)
            }
            if denied || (failed && auto) {
                Link(denied ? tr("Разрешить уведомления") : tr("Проверить фоновое обновление"),destination:URL(string:UIApplication.openSettingsURLString)!)
            }
        } header: { Text(tr("Подпись приложений")) }
        footer: { Text(AppLanguage.choose(
            "Начинаем за 48 часов. При низком заряде можем подождать зарядки до последних 6 часов. Время выбирает iOS. Нужны интернет, VPN и доступ к ключам. Если пришло напоминание, открой Harness и нажми «Обновить все».",
            "Починаємо за 48 годин. За низького заряду можемо почекати на заряджання до останніх 6 годин. Час обирає iOS. Потрібні інтернет, VPN і доступ до ключів. Якщо прийшло нагадування, відкрий Harness і натисни «Оновити всі».",
            "Refresh starts up to 48 hours before expiry. Low battery may delay it until charging or the last 6 hours. iOS decides when it runs. Internet, VPN and key access are required. If reminded, open Harness and tap Refresh All.")) }
    }
}
