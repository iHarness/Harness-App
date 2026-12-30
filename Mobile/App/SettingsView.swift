import LocalAuthentication
import SwiftUI

struct SettingsView: View {
    @AppStorage(AppLanguage.key) private var language = "system"
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var bridge = PhoneBridge.shared
    @State private var email = SavedAccount.load()?.email ?? ""
    @State private var saved = SavedAccount.load()?.email
    @State private var password = ""
    @State private var busy = false
    @State private var code = ""
    @State private var problem = ""
    @State private var message = ""
    @State private var loaded = false
    @State private var selected: Certificate?
    @State private var vpn = false
    @State private var setup = false
    @State private var icon = UIApplication.shared.alternateIconName ?? ""
    @AppStorage("selectedArt") private var art = ""
    private let choices = [("",tr("Обычная")),("Winter",tr("Новый год")),("Anime",tr("Аниме")),("Dark",tr("Ночная")),("Minimal",tr("Минимализм")),("Glass",tr("Стекло")),("Midnight",tr("Полночь")),("OLED","OLED")]

    @AppStorage("lockAccounts") private var lockAccounts = false
    @Environment(\.scenePhase) private var phase
    @State private var unlocked = false
    @State private var auth:LAContext?
    @AppStorage("appearance") private var theme = "system"

    private func lock() {
        auth?.invalidate()
        auth = nil
        unlocked = false
        selected = nil
        password = ""
        loaded = false
    }

    private func authenticate(enable:Bool) {
        guard auth == nil else { return }
        let context = LAContext()
        auth = context
        let reason = AppLanguage.choose("Управление аккаунтом Apple","Керування акаунтом Apple","Manage your Apple account")
        Task { @MainActor in
            let ok = (try? await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:reason)) == true
            guard context === auth else { return }
            auth = nil
            if ok {
                lockAccounts = enable
                unlocked = true
                problem = ""
            } else {
                problem = AppLanguage.choose("Не удалось подтвердить вход. Проверь код-пароль iPhone.","Не вдалося підтвердити вхід. Перевір код допуску iPhone.","Could not verify. Check your iPhone passcode.")
            }
        }
    }

    @ViewBuilder private var protectedAccount:some View {
        Section {
            if lockAccounts && !unlocked {
                Button { authenticate(enable:true) } label: {
                    Label(AppLanguage.choose("Открыть аккаунт и сертификаты","Відкрити акаунт і сертифікати","Unlock account and certificates"),systemImage:"lock.fill")
                }
            } else {
                Toggle(AppLanguage.choose("Защита аккаунта","Захист акаунта","Protect account"),isOn:Binding(get:{ lockAccounts },set:{ authenticate(enable:$0) }))
                if lockAccounts { Button(AppLanguage.choose("Заблокировать","Заблокувати","Lock now")) { lock() } }
            }
        } footer: {
            Text(AppLanguage.choose("Face ID или код iPhone защищает управление аккаунтом и сертификатами. Фоновое обновление продолжит работать.","Face ID або код iPhone захищає керування акаунтом і сертифікатами. Фонове поновлення працюватиме далі.","Face ID or your passcode protects account and certificate management. Background refresh remains available."))
        }
        if !lockAccounts || unlocked { accountSection; certificateSection }
    }

    private func fetch(_ account: SavedAccount, save: Bool = false, remove: Certificate? = nil) {
        guard !busy else { return }
        busy = true; code = ""; problem = ""; message = ""; bridge.stage = 3
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                PhoneBridge.shared.certificates(account, remove: remove)
            }.value
            busy = false; code = ""
            guard result == 0 else {
                switch result {
                case 23: problem = tr("Введи тот же аккаунт Apple, который использовал на ПК для установки Harness.")
                case 31: problem = tr("Сервис входа временно недоступен. Проверь интернет и попробуй позже.")
                case 38: problem = tr("Код не принят. Начни вход заново.")
                case 43,44: problem = tr("Список изменился или недоступен. Обнови его ещё раз.")
                case 45: problem = tr("Apple не отключила сертификат. Проверь список перед повтором.")
                case 42: problem = tr("Ответ от Apple задержался. Обнови список перед повтором.")
                default: problem = tr("Не удалось войти. Проверь почту и пароль аккаунта Apple, затем повтори.")
                }
                return
            }
            if save {
                do { try account.save(); FirstSetup.clearHint(after:account); saved = account.email; password = ""; message = tr("Аккаунт сохранён на этом iPhone.") }
                catch { problem = tr("Не удалось сохранить вход. Разблокируй iPhone."); return }
            }
            loaded = true
            if remove != nil { message = tr("Apple подтвердила отключение. Теперь повтори установку.") }
        }
    }

    private var accountSection: some View {
        Section {
            if let saved {
                Label(saved,systemImage:"person.crop.circle.fill").lineLimit(2)
                Button(tr("Забыть аккаунт на iPhone"),role:.destructive) {
                    if let saved = SavedAccount.load() { _ = Vault.remove(saved.importID) }
                    if Vault.remove(SavedAccount.key) == errSecSuccess {
                        self.saved = nil; loaded = false; email = ""; password = ""; bridge.certs = []; message = ""; problem = ""
                    } else { problem = tr("Не удалось удалить сохранённый вход. Разблокируй телефон.") }
                }
            } else {
                if FirstSetup.available {
                    Button(FirstSetup.title) { setup = true }
                        .sheet(isPresented:$setup) {
                            FirstSetup { _ in setup = false; email = FirstSetup.hint }
                        }
                }
                Text(tr("Введи тот же аккаунт Apple, с которым установил Harness на ПК."))
                TextField(tr("Почта или телефон"),text:$email).keyboardType(.emailAddress).textContentType(.username).autocorrectionDisabled().textInputAutocapitalization(.never)
                SecureField(tr("Пароль Apple"),text:$password).textContentType(.password)
                Button(tr("Войти и сохранить")) {
                    fetch(SavedAccount(email:email.trimmingCharacters(in:.whitespacesAndNewlines),password:password),save:true)
                }.disabled(password.isEmpty || email.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        } header: { Text(tr("Аккаунт Apple")) }
        footer: { Text(tr("Harness хранит данные входа в защищённой связке ключей этого iPhone. Apple может повторно запросить код. Для входа используется сервис ani3.stikstore.app.")) }
    }

    private var certificateSection: some View {
        Section {
            Text(tr("Сертификат даёт право устанавливать приложения. Если места нет, открой «Добавить IPA» → «Другие способы и настройки» → «Перенести подпись с ПК». Оставь сертификат Harness включённым."))
            Button(loaded ? tr("Обновить список") : tr("Показать сертификаты")) {
                if let account = SavedAccount.load() { fetch(account) } else { problem = tr("Сначала войди в аккаунт выше.") }
            }.disabled(saved == nil)
            if loaded && bridge.certs.isEmpty { Text(tr("У Apple нет сертификатов для этого аккаунта.")).foregroundStyle(.secondary) }
            if loaded {
                ForEach(Array(bridge.certs.enumerated()),id:\.offset) { _, cert in
                    VStack(alignment:.leading,spacing:6) {
                        Text(cert.name).font(.headline)
                        if !cert.serial.isEmpty { Text(tr("Номер …") + String(cert.serial.suffix(6))).font(.caption).foregroundStyle(.secondary) }
                        if let expiry = cert.expires { Text(tr("До ") + DisplayDate.string(Date(timeIntervalSince1970:expiry),time:false)).font(.subheadline) }
                        if cert.protected { Label(tr("Используется Harness"),systemImage:"lock.fill").foregroundStyle(.blue) }
                        else if cert.canRemove { Button(tr("Отключить"), role:.destructive) { selected = cert }.buttonStyle(.borderless) }
                        else { Text(tr("Не удалось проверить, нужен ли он Harness. Отключение заблокировано.")).font(.caption) }
                    }.padding(.vertical,4)
                }
            }
        } header: { Text(tr("Сертификаты")) }
        footer: { Text(tr("Отключённый сертификат нельзя вернуть. Приложения, установленные с его помощью, могут перестать открываться.")) }
    }

    private var iconsSection: some View {
        Section(tr("Иконка Harness")) {
            ForEach(choices,id:\.0) { value,title in
                Button {
                    UIApplication.shared.setAlternateIconName(value.isEmpty ? nil : value) { error in
                        DispatchQueue.main.async {
                            if error != nil { problem = tr("iPhone не сменил иконку. Закрой настройки и попробуй ещё раз.") }
                            else { icon = value; art = value; problem = "" }
                        }
                    }
                } label: {
                    HStack(spacing:14) {
                        Image(value.isEmpty ? "Mark" : "Preview" + value).resizable().frame(width:52,height:52).clipShape(.rect(cornerRadius:12))
                        Text(title).foregroundStyle(Color.primary)
                        Spacer()
                        if icon == value { Image(systemName:"checkmark.circle.fill").foregroundStyle(.blue) }
                    }
                }.disabled(!UIApplication.shared.supportsAlternateIcons)
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if busy {
                    Section {
                        if bridge.stage == 4 {
                            Text(tr("Введи код, который Apple прислала на твоё устройство."))
                            SecureField(tr("6 цифр"),text:$code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                            Button(tr("Подтвердить")) { bridge.submit(Int32(code) ?? -1); code = "" }.disabled(code.count != 6 || Int32(code) == nil)
                            Button(tr("Отменить")) { bridge.submit(-1) }
                        } else { ProgressView(tr("Ждём ответ Apple…")) }
                    }
                } else {
                    if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
                    if !message.isEmpty { Text(message).foregroundStyle(.blue) }
                    ReleaseSettings()
                    RenewalSettings()
                    Section {
                        Picker(AppLanguage.choose("Язык","Мова","Language"),selection:$language) {
                            Text(AppLanguage.choose("Как на iPhone","Як на iPhone","Match iPhone")).tag("system")
                            Text("Українська").tag("uk")
                            Text("English").tag("en")
                            Text("Русский").tag("ru")
                        }
                    }
                    AppearanceSettings()
                    Section {
                        NavigationLink { StorageView() } label: {
                            Label(AppLanguage.choose("Копии и хранилище","Копії та сховище","Backups and storage"),systemImage:"externaldrive")
                        }
                    }
                    protectedAccount
                    Section(tr("Подключение")) {
                        Button(tr("Проверить VPN")) { vpn = true }
                        Text((try? Vault.read(Vault.pairing)) == nil ? tr("Открой «Добавить IPA», чтобы связать iPhone с ПК.") : tr("Файл для связи с iPhone сохранён.")).foregroundStyle(.secondary)
                    }
                    Section {
                        Link(destination:URL(string:"https://iharness.github.io/Harness-Website/support.html#"+AppLanguage.current)!) {
                            Label(AppLanguage.choose("Поддержать Harness","Підтримати Harness","Support Harness"),systemImage:"heart")
                        }
                        ReportIssue()
                    }
                    HiddenApps()
                    iconsSection
                }
                AuthorLink()
            }
            .scrollContentBackground(theme == "oled" ? .hidden : .automatic)
            .background(theme == "oled" ? Color.black : Color.clear)
            .onDisappear { lock() }
            .onChange(of:phase) { if phase == .background { lock() } }
            .onAppear {
                if !busy {
                    saved = SavedAccount.load()?.email
                    email = saved ?? FirstSetup.hint
                    icon = UIApplication.shared.alternateIconName ?? ""
                }
            }
            .navigationTitle(tr("Настройки"))
            .toolbar { if !busy && !embedded { Button(tr("Готово")) { dismiss() } } }
            .interactiveDismissDisabled(busy)
            .sheet(isPresented:$vpn) { ConnectionView() }
            .alert(tr("Отключить сертификат?"),isPresented:Binding(get:{selected != nil},set:{ if !$0 {selected=nil} }),presenting:selected) { cert in
                Button(tr("Отключить"),role:.destructive) {
                    if let account = SavedAccount.load(), cert.canRemove { fetch(account,remove:cert) }
                }
                Button(tr("Отмена"),role:.cancel) {}
            } message: { cert in Text(AppLanguage.choose("\(cert.name) · …\(cert.serial.suffix(6)). Некоторые приложения могут перестать запускаться. Отменить это действие нельзя.", "\(cert.name) · …\(cert.serial.suffix(6)). Деякі програми можуть перестати запускатися. Скасувати цю дію неможливо.", "\(cert.name) · …\(cert.serial.suffix(6)). Some apps may stop opening. This action is permanent.")) }
        }
    }
}

private struct HiddenApps: View {
    @State private var hidden = Renewals.records.filter { UserDefaults.standard.bool(forKey:"hidden."+$0.id) }
    var body: some View {
        Group {
            if !hidden.isEmpty {
                Section(tr("Скрытые приложения")) {
                    ForEach(hidden) { app in
                        Button(tr("Вернуть в список · ") + app.name) {
                            UserDefaults.standard.removeObject(forKey:"hidden."+app.id)
                            hidden.removeAll { $0.id == app.id }
                        }
                    }
                }
            }
        }.onAppear { hidden = Renewals.records.filter { UserDefaults.standard.bool(forKey:"hidden."+$0.id) } }
    }
}
