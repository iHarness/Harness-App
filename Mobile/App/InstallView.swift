import SwiftUI
import UniformTypeIdentifiers

// Only use the advertised port. The connection always goes to the local tunnel peer.
final class PairingPorts: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    @Published var ports: Set<Int> = []
    func start() {
        browser.delegate = self
        browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
    }
    func stop() { browser.stop(); services.forEach { $0.stop() }; services.removeAll() }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        if (1024...65535).contains(sender.port) { ports.insert(sender.port) }
    }
}

struct InstallView: View {
    var renewal: SignedApp? = nil
    var batch: [SignedApp] = []
    var upgrade = false
    @State private var progressName = ""
    @State private var done = Set<String>()
    var spotify = false
    var incoming: URL? = nil
    @State private var pending = DirectDownload.pending
    @State private var restart = false
    @State private var bytes: Int64 = 0
    @State private var total: Int64?
    @State private var speed = 0.0

    @StateObject private var progress = InstallProgress()
    private var liveStatus: InstallActivity.ContentState? {
        guard busy else { return nil }
        let text = !fetch.stage.isEmpty ? fetch.stage : !downloadStage.isEmpty ? downloadStage : stage
        var value:Int?
        if fetch.stage == tr("Загружаем Spotify") { value = fetch.bytes * 100 / Transfer.size }
        else if !downloadStage.isEmpty, let total, total > 0 { value = Int(100 * Double(bytes) / Double(total)) }
        else if bridge.stage == 8 { value = Int(bridge.percent) }
        return .init(stage:text,percent:value.map { min(100,max(0,$0))/5*5 })
    }

    @State private var connectionPlan = ConnectionPlan()
    private func offerRepair(_ error: Int32, for operation: ConnectionPlan.Operation) {
        guard bridge.stage == -1, ConnectionPlan.canRepair(error), appPhase == .active else { return }
        connected = false
        connectionPlan.prepare(operation)
        vpn = true
    }

    private func afterRepair() {
        let operation = connectionPlan.take()
        guard !busy, ready, appPhase == .active else { return }
        switch operation {
        case .install(let url): run(url,allowRepair:false)
        case .renewAll: renewAll(allowRepair:false)
        case nil: break
        }
    }

    private var connectionSheet: some View {
        Group {
            if connectionPlan.pending != nil {
                ConnectionView(continuation: { mode in connectionPlan.approve(mode:mode) })
            } else {
                ConnectionView()
            }
        }
    }

    private func renewAll(allowRepair:Bool = true) {
        guard !busy else { return }
        busy = true
        problem = ""
        lastError = 0
        Task {
            defer { busy = false; progressName = ""; resuming = false }
            let remaining = RenewalPlan.remaining(batch,completed:done)
            Renewals.begin(remaining.count)
            var missing = [String]()
            for item in remaining {
                guard Renewals.source(item) != nil else { missing.append(item.name); continue }
                progressName = item.name
                bridge.stage = -1
                bridge.appleError = 0
                let status = await Renewals.attempt(item,background:false,ports:discovery.ports.sorted(),upgrade:upgrade)
                if status == 72 { continue }
                if status == 66 && item.id != "orbit" { missing.append(item.name + tr(" (срок пока не изменился)")); continue }
                guard status == 0 else {
                    problem = item.name + " · " + explain(status)
                    lastError = status
                    if allowRepair { offerRepair(status,for:.renewAll) }
                    return
                }
                done.insert(item.id)
            }
            if missing.isEmpty { complete = true }
            else { problem = tr("Срок не продлён. Нажми «Обновить» отдельно и выбери IPA, если потребуется. ") + missing.joined(separator:", ") }
        }
    }
    @Environment(\.scenePhase) private var appPhase
    @State private var leftWhileWaiting = false
    @State private var resuming = false
    @State private var initialized = false
    let pc: () -> Void
    @State private var signing = false
    @State private var imported = false
    @State private var downloadStage = ""
    @ObservedObject private var fetch = SpotifyFetch.shared
    @State private var saved = Transfer.saved
    @State private var partial = Transfer.partial
    @State private var files = LocalFiles.list()
    @State private var advanced = false
    @State private var deleting: URL?
    @State private var link = ""
    @State private var request: Task<Void,Never>?
    private func downloadIPA() {
        guard !busy, link.utf8.count < 4096, let url = URL(string:link.trimmingCharacters(in:.whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil else {
            problem = tr("Вставь прямую HTTPS-ссылку на IPA."); return
        }
        busy = true; downloadStage = tr("Загружаем IPA на iPhone"); problem = ""; lastError = 0
        bytes = 0; total = nil; speed = 0
        request = Task {
            defer { busy = false; downloadStage = ""; request = nil; pending = DirectDownload.pending }
            do {
                let transfer = DirectDownload(url) { n,size,rate in
                    Task { @MainActor in
                        if n < 0 { downloadStage = tr("Проверяем сохранённый файл"); request = nil }
                        else { bytes = n; total = size; speed = rate }
                    }
                }
                file = try await transfer.run()
                files = LocalFiles.list(); link = ""
            } catch DirectDownload.Failure.restart {
                restart = true
            } catch {
                if !Task.isCancelled {
                    problem = (error as? CocoaError)?.code == .fileWriteOutOfSpace ? explain(37) :
                       tr("Проверь прямую ссылку на IPA, свободное место и доступ Harness к сотовым данным.")
                }
            }
        }
    }
    @State private var queued = false

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var bridge = PhoneBridge.shared
    @StateObject private var discovery = PairingPorts()
    @State private var busy = false
    @State private var connected = false
    @State private var file: URL?
    @State private var pairingPicker = false
    @State private var picker = false
    @State private var vpn = false
    @State private var hasPair = (try? Vault.read(Vault.pairing)) != nil
    @State private var usb = ""
    @State private var account = SavedAccount.load()?.email
    @State private var settings = false
    @State private var code = ""
    @State private var lastError: Int32 = 0
    @State private var problem = ""
    @State private var complete = false
    private var pairingType: String {
        if #available(iOS 28, *) { return tr("Версия iOS не проверена. Используй установку через ПК.") }
        return tr("Открой Harness на ПК, подключи iPhone кабелем и нажми «Получить с ПК по USB». Это нужно один раз.")
    }
    private var stage: String {
        switch bridge.stage {
        case 16: return tr("Подписано · ещё не установлено")
        case 17: return tr("Проверяем передачу данных через VPN")
        case 15: return tr("Ищем службу установки на этом iPhone")
        case 1: return tr("Проверяем файл приложения")
        case 2: return tr("Подключаемся к iPhone")
        case 3: return tr("Входим в аккаунт Apple")
        case 4: return tr("Подтверди вход")
        case 5: return tr("Проверяем аккаунт")
        case 6:
            switch bridge.percent {
            case 0..<10: return tr("Проверяем подпись Harness")
            case 10..<15: return tr("Регистрируем приложение")
            case 15..<20: return tr("Получаем разрешение Apple")
            default: return tr("Подписываем приложение")
            }
        case 7: return tr("Начинаем установку")
        case 8: return bridge.percent < 70 ? tr("Передаём файлы на iPhone") : tr("Устанавливаем приложение")
        case 9: return tr("Сохраняем дату обновления")
        default: return tr("Проверяем связь")
        }
    }
    private var transferButton: some View {
        Button(tr("Перенести подпись с ПК")) {
            do { signing = true; usb = try Vault.requestPair(signing:true); problem = ""; imported = false }
            catch { problem = explain(36) }
        }
    }

    private func explain(_ n: Int32) -> String {
        switch n {
        case 10,11,14: return tr("Нужно заново связать телефон с компьютером. ") + pairingType
        case 12: return tr("Не удалось открыть соединение со службой установки iPhone.")
        case 60: return tr("Установка отменена. Исходный IPA сохранён.")
        case 71: return tr("Не удалось получить проверенную версию Harness. Проверь интернет и повтори попытку.")
        case 72: return tr("Приложения уже нет на iPhone. Оно убрано из списка. Файл IPA сохранён.")
        case 73: return tr("Не удалось проверить список на iPhone. Включи VPN и потяни список вниз. Приложение не переустановлено.")
        case 70: return tr("iPhone не сообщил, как подключиться. Включи VPN и попробуй с Wi-Fi.")
        case 62: return tr("Служба установки iPhone отклонила соединение. Попробуй подключиться к Wi-Fi без компьютера.")
        case 63: return tr("Изменился маршрут VPN. Переподключи тот же профиль и повтори установку.")
        case 64: return tr("iOS запретила подключение. Проверь доступ Harness к локальной сети.")
        case 66: return tr("Apple пока не продлила срок. Попробуй позже.")
        case 67: return tr("Не удалось проверить копию Harness. Установка остановлена.")
        case 68: return tr("Выбери сохранённый IPA этого приложения.")
        case 69: return tr("Не удалось проверить новую дату. Открой список приложений.")
        case 65: return tr("Время ожидания истекло. Исходный IPA сохранён. Для новой попытки нажми «Установить».")
        case 61: return tr("Этот IPA или аккаунт не подходит для обновления выбранного приложения. Установка отменена.")
        case 13: return tr("iPhone ответил, но канал установки не открылся. Перезапусти VPN Harness и проверь связь.")
        case 16: return tr("Не найден VPN Harness. Отключи другие VPN и включи Harness или LocalDevVPN.")
        case 55: return tr("Есть соединение, но iPhone не начал проверку связи. Повтори проверку после разблокировки.")
        case 56: return tr("VPN работает. iPhone не ответил вовремя. Разблокируй телефон и повтори проверку.")
        case 57: return tr("VPN включён, но данные не проходят. Выключи и снова включи профиль Harness.")
        case 58: return tr("iOS ограничила поиск служб. Проверь доступ Harness к локальной сети в настройках iPhone.")
        case 59: return tr("VPN работает, но iPhone не сообщил, как подключиться к службе установки. Подключись к Wi-Fi и нажми «Проверить связь». Компьютер не нужен.")
        case 15: return tr("iPhone не разрешил установку. Попробуй через ПК.")
        case 20: return tr("Этот файл не подходит. Выбери другой IPA. Чтобы продлить подпись Harness, нажми «Обновить» рядом с ним.")
        case 21,22,23,24,30,46: return tr("Проверь аккаунт Apple в настройках Harness. Он должен совпадать с тем, который использовали на ПК.")
        case 25: return tr("Не удалось подготовить приложение к установке. Попробуй другой IPA или установи через ПК.")
        case 32: return tr("Apple отклонила запрос на новый сертификат. Свободные App ID здесь не помогут. Если подпись ещё не перенесена, подключи iPhone к ПК, с которого установлен Harness. Используй тот же аккаунт Apple.")
        case 47: return tr("Не удалось получить подпись. Проверь интернет. Если Harness установлен с ПК, можно перенести его подпись.")
        case 48: return tr("Не удалось зарегистрировать приложение у Apple. Проверь список «ID застосунків» на ПК.")
        case 49: return tr("Не удалось настроить разрешения приложения. Попробуй версию без расширений или установи через ПК.")
        case 50: return tr("Не удалось скачать разрешение Apple. Проверь интернет и повтори установку.")
        case 51: return tr("Не удалось подписать файлы приложения. Попробуй другой IPA или установи через ПК.")
        case 26: return tr("Установка прервалась. Проверь свободное место и попробуй ещё раз.")
        case 31: return tr("Не удалось войти. Проверь интернет и попробуй позже.")
        case 33: return tr("Apple ограничила число установленных приложений. Проверь, есть ли свободное место для ещё одного.")
        case 34: return tr("Apple пока не разрешает добавлять новые приложения. Проверь доступные даты на ПК в «ID застосунків».")
        case 35: return tr("Не подошла версия для часов. На ПК выбери «Лише iPhone».")
        case 36: return tr("Разблокируй iPhone и повтори попытку.")
        case 37: return tr("Освободи место на iPhone и попробуй снова.")
        case 38: return tr("Код не принят. Повтори вход.")
        case 39: return tr("Включи режим разработчика в настройках конфиденциальности iPhone.")
        case 52: return tr("Загрузка прервалась. Разреши сотовые данные для Harness в настройках iPhone и проверь интернет. Готовые части сохранены.")
        case 53: return tr("Загрузка приостановлена. Готовые части сохранены.")
        case 54: return tr("Файл отличается от проверенной версии. Установка отменена. Проверь источник.")
        case 41: return tr("Дождись окончания предыдущей установки.")
        case 42: return tr("Ответ задержался. Перед повтором проверь, появилась ли иконка.")
        default: return tr("Перезапусти Harness или установи приложение через ПК.")
        }
    }
    @StateObject private var monitor = RouteMonitor()
    @State private var checks: [String] = []
    private func diagnose() {
        guard !busy else { return }
        checks = []; busy = true; problem = ""; lastError = 0; connected = false
        code = ""; bridge.appleError = 0; bridge.stage = -1
        Task {
            defer { busy = false; code = "" }
            @MainActor func failed(_ n:Int32) { lastError = n; problem = explain(n) }
            let root = URL.applicationSupportDirectory
            if let capacity = try? root.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity {
                let bytes = (try? file?.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
                guard capacity > max(1_048_576,bytes) else { failed(37); return }
                checks.append(AppLanguage.choose("Свободно","Вільно","Available") + " · " + ByteCountFormatter.string(fromByteCount:Int64(capacity),countStyle:.file))
            }
            hasPair = (try? Vault.read(Vault.pairing))?.isEmpty == false
            guard hasPair else { failed(10); return }
            checks.append(tr("Настройка сохранена"))
            if monitor.route == "offline" {
                problem = AppLanguage.choose("Включи интернет и повтори проверку.","Увімкни інтернет і повтори перевірку.","Connect to the internet and try again.")
                return
            }
            if discovery.ports.isEmpty { try? await Task.sleep(for:.milliseconds(800)) }
            let ports = discovery.ports.sorted()
            let result = await Task.detached { PhoneBridge.shared.execute(url:nil,ports:ports) }.value
            guard result == 0 else { failed(result); return }
            connected = true
            checks.append(tr("iPhone подключён"))
            guard let saved = SavedAccount.load() else { failed(46); return }
            bridge.certs = []; bridge.stage = 3
            let status = await Task.detached { PhoneBridge.shared.certificates(saved,remove:nil) }.value
            guard status == 0 else { failed(status); return }
            checks.append("Apple ID")
            let valid = bridge.certs.filter { ($0.expires ?? 0) > Date().timeIntervalSince1970 }.count
            checks.append(AppLanguage.choose("Действующие сертификаты","Чинні сертифікати","Valid certificates") + " · " + String(valid))
        }
    }
    private func run(_ url: URL?, allowRepair:Bool = true) {
        guard !busy else { return }
        busy = true; problem = ""; complete = false; code = ""
        bridge.stage = -1; bridge.appleError = 0
        lastError = 0
        Task {
            if discovery.ports.isEmpty { try? await Task.sleep(for:.milliseconds(800)) }
            let ports = discovery.ports.sorted()
            if renewal != nil && url != nil { Renewals.begin(1) }
            let remoteFile = url?.path == Transfer.file.path
            let expected = url == nil ? "" : renewal?.id ?? ""
            var result = await Task.detached(priority: .userInitiated) {
                PhoneBridge.shared.execute(url: url, ports: ports, spotify:remoteFile,expectedID:expected)
            }.value
            if result == 0, let renewal, url != nil {
                result = Renewals.verify(renewal)
                if result == 0 { UserDefaults.standard.set(1,forKey:"renewedCount") }
            }
            saved = Transfer.saved; partial = Transfer.partial
            busy = false; code = ""
            resuming = false; leftWhileWaiting = false
            if result == 0 { connected = true; complete = url != nil }
            else {
                lastError = result
                problem = explain(result)
                if result <= 16 || (55...59).contains(result) || (62...64).contains(result) { connected = false }
                if allowRepair, let url { offerRepair(result,for:.install(url)) }
            }
        }
    }
    private func saveSpotify(onPC: Bool) {
        guard !busy else { return }
        busy = true; problem = ""; lastError = 0; bridge.appleError = 0; bridge.stage = -1
        Task {
            defer { busy = false; downloadStage = ""; saved = Transfer.saved; partial = Transfer.partial }
            let result = await fetch.fetch()
            guard result == 0 else { problem = explain(result); return }
            if onPC {
                downloadStage = tr("Добавляем в очередь ПК")
                do {
                    try await Task.detached { try Transfer.enqueue(Transfer.file,title:"Spotify · 7.5.1") }.value
                    queued = true
                } catch { problem = tr("Не удалось добавить файл в очередь ПК. Проверь свободное место.") }
            }
        }
    }
    private var ready: Bool { hasPair && account != nil && usb.isEmpty }
    @ViewBuilder private var choices: some View {
        if batch.isEmpty { standardChoices }
        else {
            Section {
                ForEach(RenewalPlan.ordered(batch)) { app in
                    Label(app.name,systemImage:done.contains(app.id) ? "checkmark.circle.fill" : "app")
                    if Renewals.source(app) == nil { Text(tr("Нужен исходный IPA")).foregroundStyle(.secondary) }
                }
                if account == nil { Button(tr("Войти в аккаунт Apple")) { settings = true } }
                if ready { Button(upgrade ? tr("Скачать и установить") : tr("Обновить на iPhone")) { renewAll() }.font(.headline) }
            } footer: { Text(tr("Включи VPN. Harness обновится последним и может закрыться. Открой его снова и проверь дату.")) }
        }
    }
    @ViewBuilder private var standardChoices: some View {
        if let renewal {
            Section {
                Label(renewal.name,systemImage:"arrow.clockwise.circle").font(.headline)
                Text(tr("Harness проверит, что подпись и файл подходят для обновления. Удалять приложение не нужно."))
                if let file {
                    Text(file.lastPathComponent).foregroundStyle(.secondary)
                    if ready { Button(tr("Обновить на iPhone")) { run(file) }.font(.headline) }
                } else { Text(tr("Выбери исходный IPA один раз. После успешного обновления Harness запомнит файл.")) }
            }
        }
        if spotify && file == nil {
            Section {
                Label("Spotify Reincarnated", systemImage:"music.note").font(.title3.bold())
                Text(saved ? tr("Сохранено на iPhone · повторная загрузка не нужна") : tr("Patched 7.5.1 · 143 МБ · можно через 4G/5G")).foregroundStyle(.secondary)
                if ready {
                    Button(saved ? tr("Установить") : tr("Загрузить и установить")) { run(Transfer.file) }.font(.headline)
                }
                if !saved {
                    Button(partial ? tr("Продолжить загрузку без VPN") : tr("Только скачать без VPN")) { saveSpotify(onPC:false) }
                }
                Link(tr("Сторонняя сборка · проверить источник"),destination:URL(string:"https://github.com/SideloadLabs/EeveeSpotifyReincarnated/releases/tag/7.5.1")!)
            }
        } else {
            Section {
                if let file, renewal == nil {
                    Label(file.lastPathComponent,systemImage:"checkmark.circle")
                    if ready { Button(tr("Установить на iPhone")) { run(file) }.font(.headline) }
                }
                Button { pairingPicker = false; picker = true } label: {
                    Label(file == nil ? tr("Выбрать IPA в Файлах") : tr("Выбрать другой IPA"),systemImage:"doc.badge.plus")
                }
            } footer: { Text(tr("Файл останется в Harness даже после ошибки. Устанавливай только приложения из знакомых источников.")) }
            if let pending {
                Section {
                    Text(pending.host ?? "IPA").foregroundStyle(.secondary)
                    Button(AppLanguage.choose("Продолжить загрузку","Продовжити завантаження","Resume download")) {
                        link = pending.absoluteString; downloadIPA()
                    }
                }
            }
            DisclosureGroup(tr("Скачать IPA по ссылке")) {
                TextField("https://…",text:$link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(tr("Скачать на iPhone")) { downloadIPA() }.disabled(link.isEmpty)
                Text(tr("Скачивание работает без ПК и VPN. Возможен расход мобильного трафика.")).font(.footnote)
            }
            if !files.isEmpty {
                Section(tr("На этом iPhone")) {
                    ForEach(files,id:\.self) { item in
                        Button { file = item; problem = "" } label: {
                            Label(item.lastPathComponent,systemImage:item == file ? "checkmark.circle.fill" : "doc")
                        }.swipeActions { Button(tr("Удалить"),role:.destructive) { deleting = item } }
                    }
                }
            }
        }
        if account == nil { Button(tr("Войти в аккаунт Apple")) { settings = true } }
        if ready { Text(tr("Для установки включи VPN Harness. Загрузка доступна по 4G и 5G. Для установки может понадобиться Wi-Fi без компьютера.")).font(.footnote).foregroundStyle(.secondary) }
    }
    @ViewBuilder private var pairingButtons: some View {
        Button(tr("Получить с ПК по USB")) {
            do { signing = false; usb = try Vault.requestPair(); problem = "" }
            catch { problem = explain(36) }
        }
        Button(tr("Выбрать готовый файл связи")) { pairingPicker = true; picker = true }
    }
    private func resumeInstallation() {
        guard busy, bridge.stage == 16, !resuming else { return }
        resuming = true
        bridge.resumeRoute(true,ports:discovery.ports.sorted())
    }
    private var routePanel: some View {
        Group {
            if bridge.routeReason == 57 || bridge.routeReason == 63 {
                Text(tr("Нет связи через VPN. Включи интернет и переподключи тот же профиль VPN для Harness."))
            } else if bridge.routeReason == 58 {
                Text(tr("Открой настройки iPhone и разреши Harness доступ к локальной сети. Затем вернись сюда."))
                Link(tr("Открыть настройки"),destination:URL(string:UIApplication.openSettingsURLString)!)
            } else {
                Text(bridge.routeReason == 70 ? tr("iPhone не сообщил, как подключиться. Сохранённый адрес не отвечает.") : bridge.routeReason == 62 ? tr("iPhone отклонил подключение до начала установки.") : tr("iPhone пока не ответил."))
                Text(tr("Оставь VPN включённым. Подключись к Wi-Fi и вернись сюда. Компьютер не нужен."))
            }
            Text(tr("До конца отсчёта повторно подписывать не нужно."))
            HStack {
                Text(AppLanguage.choose("Попытка \(bridge.percent) из 3 · код \(bridge.routeReason)", "Спроба \(bridge.percent) з 3 · код \(bridge.routeReason)", "Attempt \(bridge.percent) of 3 · code \(bridge.routeReason)"))
                Spacer()
                Text(bridge.routeDeadline,style:.timer).monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            Button(tr("Проверить и установить")) { resumeInstallation() }.font(.headline).disabled(resuming)
            Button(tr("Отменить"),role:.cancel) { bridge.resumeRoute(false) }.disabled(resuming)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !fetch.stage.isEmpty || !downloadStage.isEmpty {
                    Section {
                        Text(fetch.stage.isEmpty ? downloadStage : fetch.stage).font(.headline)
                        if fetch.stage == tr("Загружаем Spotify") {
                            DownloadMeter(bytes:Int64(fetch.bytes),total:Int64(Transfer.size),speed:fetch.speed*1e6)
                            Button(tr("Пауза")) { fetch.cancel() }
                        } else if let request {
                            DownloadMeter(bytes:bytes,total:total,speed:speed)
                            Button(tr("Пауза")) { request.cancel() }
                        } else { ProgressView() }
                    }
                } else if queued {
                    Section {
                        Text(tr("Spotify в очереди ПК. Установка ещё не началась."))
                        Text(tr("Подключи iPhone кабелем, открой Harness на ПК и нажми «З iPhone»."))
                        Button(tr("Готово")) { dismiss() }
                    }
                } else if busy {
                    Section {
                        if bridge.stage == 8 { ProgressView(value: Double(bridge.percent),total:100) }
                        else if bridge.stage != 4 && bridge.stage != 16 { ProgressView() }
                        if !progressName.isEmpty { Text(progressName).font(.title3.bold()) }
                        Text(stage).font(.headline)
                        if bridge.stage == 16 {
                            routePanel
                        }
                        if bridge.stage == 4 {
                            SecureField(tr("6 цифр от Apple"), text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                            Button(tr("Подтвердить")) { bridge.submit(Int32(code) ?? -1); code = "" }
                                .disabled(code.count != 6 || Int32(code) == nil)
                            Button(tr("Отменить")) { bridge.submit(-1) }
                        }
                    } footer: { Text(tr("Оставь Harness открытым и не выключай VPN.")) }
                } else if complete {
                    Section {
                        VStack(spacing:16) {
                            Image(systemName:"checkmark.circle.fill").font(.largeTitle).foregroundStyle(.green).accessibilityHidden(true)
                            Text(renewal == nil && batch.isEmpty ? tr("Приложение установлено") : tr("Обновление установлено")).font(.title2.bold())
                            Text(batch.isEmpty ? tr("Найди приложение на экране «Домой» или в библиотеке приложений.") : tr("Открой Harness снова и проверь даты.")).foregroundStyle(.secondary)
                            Button(tr("Готово")) { dismiss() }.buttonStyle(.borderedProminent).controlSize(.large)
                        }.frame(maxWidth:.infinity).multilineTextAlignment(.center).padding(.vertical,20)
                    }
                } else {
                    if !problem.isEmpty {
                        Section {
                            Text(problem).foregroundStyle(.orange)
                            if lastError == 32 && hasPair && account != nil && usb.isEmpty { transferButton }
                            ReportIssue(errorCode:Int32(lastError))
                            if [21,22,23,24,30,32,46].contains(lastError) {
                                Button(lastError == 32 ? tr("Управлять сертификатами") : tr("Открыть настройки")) { settings = true }
                            }
                            if lastError > 0 && bridge.appleError != 0 { Text(AppLanguage.choose("Код Apple · \(bridge.appleError)", "Код Apple · \(bridge.appleError)", "Apple code · \(bridge.appleError)")) }
                            if lastError > 0 { Text(AppLanguage.choose("Код Harness · \(lastError)", "Код Harness · \(lastError)", "Harness code · \(lastError)")).font(.caption).foregroundStyle(.secondary) }
                            if lastError == 58 || lastError == 64 { Link(tr("Настройки Harness"),destination:URL(string:UIApplication.openSettingsURLString)!) }
                            if [16,57,63].contains(lastError) {
                                Button(ConnectionView.repairTitle) { vpn = true }
                            } else if [12,13,55,56,58,59,62,64,70].contains(lastError) {
                                Button(tr("Проверить связь ещё раз")) { run(nil) }
                            }
                        }
                    }
                    if #available(iOS 28, *) { Text(pairingType) } else {
                        choices
                        if usb.isEmpty {
                            DoctorPanel(route:monitor.route,results:checks,check:diagnose)
                        }
                        if !hasPair || !usb.isEmpty || [10,11,12,13,14,16,32,47,55,56,57,58,59,62,63,64,70].contains(lastError) || advanced {
                            Section {
                            Label(connected ? tr("iPhone подключён") : hasPair ? tr("Настройка сохранена") : tr("Свяжи iPhone с ПК"),systemImage: connected ? "checkmark.circle.fill" : "iphone")
                            if !usb.isEmpty {
                                Text(signing ? tr("На ПК открой «Сполучення з Harness», отметь «Перенести підпис Harness на мій iPhone», введи код и подтверди передачу.") : tr("На ПК открой «Сполучення з Harness» и введи этот код."))
                                Text(usb).font(.title.monospaced().bold()).textSelection(.enabled)
                                Button(tr("Отменить")) { Vault.clearRequest(); usb = "" }
                            } else if hasPair {
                                if imported { Label(tr("Подпись сохранена. Теперь можно отключить кабель."),systemImage:"checkmark.circle").foregroundStyle(.blue) }
                                if account != nil {
                                    if lastError != 32 { transferButton }
                                }
                                Button(tr("Проверить связь")) { run(nil) }
                                DisclosureGroup(tr("Настроить заново")) { pairingButtons }
                            } else { pairingButtons }
                            Button(ConnectionView.repairTitle) { vpn = true }
                            } header: { Text(tr("Подключение")) }
                            footer: { Text(!usb.isEmpty ? tr("Подключи свой iPhone кабелем. Не сообщай код другим.") : hasPair ? tr("Настройка сохранена.") : pairingType) }
                        }
                    }
                    DisclosureGroup(tr("Другие способы и настройки"),isExpanded:$advanced) {
                        if spotify {
                            Button(tr("Выбрать свой IPA")) { pairingPicker = false; picker = true }
                            if file == nil { Button(tr("Добавить Spotify в очередь ПК")) { saveSpotify(onPC:true) }.disabled(!usb.isEmpty) }
                            if saved || partial { Button(tr("Удалить загрузку Spotify"),role:.destructive) { deleting = Transfer.file } }
                        }
                        if batch.isEmpty { Button(tr("Выбрать IPA для установки через ПК"),action:pc) }
                    }
                    AuthorLink()
                }
            }
            .confirmationDialog(tr("Удалить сохранённый файл из Harness?"),isPresented:Binding(get:{deleting != nil},set:{ if !$0 { deleting = nil } }),presenting:deleting) { item in
                Button(tr("Удалить файл"),role:.destructive) {
                    do {
                        try FileManager.default.removeItem(at:item.deletingLastPathComponent())
                        if item == file { file = nil }
                        files = LocalFiles.list(); saved = Transfer.saved; partial = Transfer.partial
                    } catch { problem = tr("Не удалось удалить файл.") }
                }
            }
            .navigationTitle((!batch.isEmpty || renewal != nil) ? tr("Обновить") : spotify ? "Spotify" : tr("Добавить IPA")).navigationBarTitleDisplayMode(.inline)
            .toolbar { if !busy { Button(tr("Закрыть")) { dismiss() } } }.tint(.accentColor)
            .interactiveDismissDisabled(busy)
            .alert(AppLanguage.choose("Начать загрузку заново?","Почати завантаження знову?","Start over?"),isPresented:$restart) {
                Button(tr("Отменить"),role:.cancel) {}
                Button(AppLanguage.choose("Начать заново","Почати знову","Start over"),role:.destructive) {
                    DirectDownload.clear(); pending = nil; downloadIPA()
                }
            } message: {
                Text(AppLanguage.choose("Файл изменился или сервер не поддерживает продолжение. Уже скачанная часть будет удалена.","Файл змінився або сервер не підтримує продовження. Завантажену частину буде видалено.","The file changed or this server cannot resume. Starting over deletes the partial download."))
            }
            .sheet(isPresented:$settings,onDismiss:{ account = SavedAccount.load()?.email; problem = "" }) { SettingsView() }
            .sheet(isPresented:$vpn,onDismiss:afterRepair) { connectionSheet }
            .onChange(of:bridge.stage) { _, stage in
                if stage != 16 { leftWhileWaiting = false; resuming = false }
            }
            .onChange(of:monitor.route) { old, new in
                guard !old.isEmpty, old != new else { return }
                connected = false; checks = []
                if busy, bridge.stage == 16, appPhase == .active, new != "offline" {
                    resumeInstallation()
                }
            }
            .onChange(of:appPhase) { _, phase in
                guard busy, bridge.stage == 16 else { return }
                if phase != .active { leftWhileWaiting = true }
                else if leftWhileWaiting { leftWhileWaiting = false; resumeInstallation() }
            }
            .onAppear {
                discovery.start()
                if !initialized, let incoming { file = incoming }
                if !initialized, let renewal { file = LocalFiles.source(id:renewal.id) }
                initialized = true
            }
            .onChange(of:liveStatus) { _, status in progress.display(status) }
            .onDisappear { progress.display(nil); discovery.stop(); if !usb.isEmpty { Vault.clearRequest() } }
            .task(id:usb) {
                while !usb.isEmpty && !Task.isCancelled {
                    do {
                        if try Vault.receive(signing:signing) { usb = ""; if signing { imported = true } else { hasPair = true }; connected = false; problem = ""; break }
                    } catch { problem = signing ? tr("Не удалось сохранить подпись. Используй тот же ПК и аккаунт, с которых установлен Harness.") : tr("Не удалось прочитать ответ ПК. Создай новый код."); Vault.clearRequest(); usb = ""; break }
                    try? await Task.sleep(for:.seconds(1))
                }
            }
            .fileImporter(isPresented:$picker,allowedContentTypes:[.item]) { result in
                do {
                    let url = try result.get()
                    if pairingPicker {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max) <= 1048576 else { throw CocoaError(.fileReadCorruptFile) }
                        try Vault.importPair(Data(contentsOf:url)); hasPair = true; connected = false
                    } else {
                        guard url.pathExtension.lowercased()=="ipa" else { throw CocoaError(.fileReadCorruptFile) }
                        busy = true; downloadStage = tr("Сохраняем IPA на iPhone"); lastError = 0
                        Task {
                            defer { busy = false; downloadStage = "" }
                            do {
                                file = try await Task.detached { try LocalFiles.save(url) }.value
                                files = LocalFiles.list()
                            } catch { problem = explain((error as? CocoaError)?.code == .fileWriteOutOfSpace ? 37 : 20) }
                        }
                    }
                    problem = ""
                } catch { problem = explain(pairingPicker ? 10 : 20) }
            }
        }
    }
}
