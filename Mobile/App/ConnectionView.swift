import SwiftUI
import CryptoKit
import Security
import UniformTypeIdentifiers

struct ProbeKeys {
    typealias Key = Curve25519.KeyAgreement.PrivateKey
    let server: Key
    let client: Key

    static func load() throws -> Self {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.smokedevv.orbit.probe",
            kSecAttrAccount as String: "wireguard-v1"
        ]
        var request = query
        request[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound {
            let keys = Self(server: Key(), client: Key())
            var item = query
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = keys.server.rawRepresentation + keys.client.rawRepresentation
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
            return keys
        }
        guard status == errSecSuccess, let data = value as? Data, data.count == 64 else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try Self(server: Key(rawRepresentation: data.prefix(32)), client: Key(rawRepresentation: data.suffix(32)))
    }

    func check() -> Int32 {
        server.rawRepresentation.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
            client.publicKey.rawRepresentation.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                orbit_probe(s.bindMemory(to: UInt8.self).baseAddress, p.bindMemory(to: UInt8.self).baseAddress)
            }
        }
    }

    var config: Data {
        Data("""
        [Interface]
        PrivateKey = \(client.rawRepresentation.base64EncodedString())
        Address = 10.77.32.2/32
        MTU = 1280

        [Peer]
        PublicKey = \(server.publicKey.rawRepresentation.base64EncodedString())
        AllowedIPs = 10.77.32.1/32
        Endpoint = 127.0.0.1:51832

        """.utf8)
    }
}

private struct ConfigDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    init(_ data: Data) { bytes = data }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct ConnectionView: View {
    static var repairTitle: String {
        AppLanguage.choose("Исправить подключение","Виправити підключення","Fix connection")
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var checking = false
    @State private var result: Int32?
    @State private var hasLocal = false
    @State private var manual = false
    @State private var document: ConfigDocument?
    @State private var exporting = false
    @State private var note = ""
    var continuation: ((Int32) -> Void)? = nil
    @State private var returning = false
    @State private var confirm = false
    @State private var launchError = false
    @State private var probe: Task<Void,Never>?
    @StateObject private var network = RouteMonitor()
    private let local = ConnectionPlan.local
    private var choose: (String,String,String) -> String {
        { AppLanguage.choose($0,$1,$2) }
    }
    private var success: Bool { ConnectionPlan.connected(result) }
    private var version: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    private var message: String {
        switch result {
        case 1: return tr("WireGuard · соединение проверено")
        case 2: return tr("Связь через VPN работает")
        case -1: return tr("VPN включён, но связи нет. Выключи и включи профиль, затем вернись в Harness. Если не помогло, импортируй свежий профиль.")
        case -2: return tr("Другое приложение заняло соединение. Закрой другие приложения для установки и проверь ещё раз.")
        case -3: return tr("Связка ключей недоступна. Разблокируй iPhone и повтори проверку.")
        default: return tr("VPN для Harness выключен. Отключи другой VPN и включи нужный профиль.")
        }
    }

    private func launch(_ url: URL) {
        guard !checking, phase == .active else { return }
        returning = true
        launchError = false
        UIApplication.shared.open(url, options: [:]) { opened in
            if !opened { returning = false; launchError = true }
        }
    }

    private func finish() {
        guard let result, success, !checking, phase == .active else { return }
        continuation?(result)
        dismiss()
    }

    private func check() {
        guard !checking && !exporting else { return }
        checking = true
        probe = Task { @MainActor in
            defer { checking = false }
            var attempt = 0
            while !Task.isCancelled {
                let code = await Task.detached(priority: .userInitiated) {
                    (try? ProbeKeys.load().check()) ?? Int32(-3)
                }.value
                guard !Task.isCancelled else { return }
                if phase != .active { return }
                if returning && (code == 0 || code == -1) && attempt < 3 {
                    attempt += 1
                    try? await Task.sleep(for:.milliseconds(700))
                    continue
                }
                result = code
                hasLocal = UIApplication.shared.canOpenURL(local)
                let resume = returning && continuation != nil && ConnectionPlan.connected(code)
                returning = false
                if ConnectionPlan.connected(code) { manual = false; note = "" }
                if resume {
                    continuation?(code)
                    dismiss()
                }
                return
            }
        }
    }

    private var shortcutPanel: some View {
        Section {
            Button { confirm = true } label: {
                Label(choose("Запустить команду","Запустити команду","Run shortcut"),systemImage:"bolt.fill")
            }
            .confirmationDialog(choose("Другой VPN выключен?","Інший VPN вимкнено?","Is your other VPN off?"),isPresented:$confirm,titleVisibility:.visible) {
                Button(choose("Да, запустить Harness VPN","Так, запустити Harness VPN","Yes, run Harness VPN")) { launch(ConnectionPlan.shortcut) }
                Button(tr("Отменить"),role:.cancel) {}
            } message: {
                Text(choose("Запускай только свою команду Harness VPN. Она может заменить активный VPN.","Запускай лише власну команду Harness VPN. Вона може замінити активний VPN.","Only run your own Harness VPN shortcut. It can replace an active VPN."))
            }
            DisclosureGroup(choose("Как настроить один раз","Як налаштувати один раз","One-time setup")) {
                Text(choose("1. Импортируй профиль Harness в WireGuard по инструкции ниже.","1. Імпортуй профіль Harness у WireGuard за інструкцією нижче.","1. Import the Harness profile into WireGuard using the steps below."))
                Text(choose("2. В «Командах» нажми + и назови команду Harness VPN.","2. У «Командах» натисни + і назви команду Harness VPN.","2. In Shortcuts tap + and name the shortcut Harness VPN."))
                Text(choose("3. Добавь действие VPN → Подключить → Harness. Затем «Открыть приложение» → Harness.","3. Додай дію VPN → Під’єднати → Harness. Потім «Відкрити програму» → Harness.","3. Add Set VPN → Connect → Harness, then Open App → Harness."))
                Text(choose("Если профиля нет в списке, включай его в WireGuard вручную.","Якщо профілю немає в списку, вмикай його у WireGuard вручну.","If the profile is missing, turn it on manually in WireGuard."))
            }
            if launchError {
                Text(choose("Не удалось открыть приложение. Включи VPN вручную.","Не вдалося відкрити програму. Увімкни VPN вручну.","Could not open the app. Enable VPN manually.")).foregroundStyle(.orange)
            }
        } header: { Text("Harness VPN · Beta") }
        footer: { Text(choose("После возврата проверим связь. После работы выключи VPN вручную.","Після повернення перевіримо зв’язок. Коли закінчиш, вимкни VPN вручну.","We’ll check the connection when you return. Turn off VPN manually when finished.")) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if checking || result == nil {
                        ProgressView(tr("Проверяем соединение…"))
                    } else {
                        Label(message, systemImage: success ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .foregroundStyle(success ? Color.blue : Color.orange)
                        if success && continuation != nil {
                            Button(choose("Продолжить","Продовжити","Continue"), action:finish).font(.headline)
                        }
                        if network.route == "offline" {
                            Text(choose("Нет сети. Для подписи нужен интернет.","Немає мережі. Для підпису потрібен інтернет.","No network. Signing requires internet access."))
                        }
                        Button(tr("Проверить ещё раз"), action: check)
                    }
                } header: { Text("iOS " + version + "") }
                footer: {
                    if continuation != nil {
                        Text(choose("После запуска команды вернись в Harness. Установка продолжится, если VPN работает.","Після запуску команди повернись у Harness. Встановлення продовжиться, якщо VPN працює.","Return to Harness after running the shortcut. Installation resumes if the VPN works."))
                    }
                }

                if !checking && result != nil {
                    if result == 0 { shortcutPanel }
                    if !manual && success {
                        Button(tr("Использовать WireGuard")) { manual = true }
                    } else {
                        Section("WireGuard") {
                            Link(tr("1. Установить WireGuard"), destination: URL(string: "https://apps.apple.com/app/id1441195209")!)
                            Text(tr("2. Сохрани Harness.conf в «На моём iPhone». Внутри личный ключ. Никому не отправляй файл."))
                            Button(tr("Сохранить файл для WireGuard")) {
                                do {
                                    document = ConfigDocument(try ProbeKeys.load().config)
                                    exporting = true
                                } catch { note = tr("Не удалось открыть связку ключей. Разблокируй iPhone.") }
                            }
                            if !note.isEmpty { Text(note).foregroundStyle(.secondary) }
                            Text(tr("3. В WireGuard нажми + → импорт из файла. Выбери Harness.conf, разреши создание VPN. После импорта удали файл из «Файлов» и «Недавно удалённых»."))
                            Text(tr("4. Отключи другой VPN, включи Harness и вернись в Harness для проверки."))
                        }
                    }
                }
                if hasLocal && !checking && result == 0 {
                    Section("LocalDevVPN") {
                        Text(tr("Отключи другой VPN. В LocalDevVPN оставь стандартные адреса, разреши подключение и вернись в Harness."))
                        Button(tr("Открыть LocalDevVPN")) { launch(local) }
                    }
                }
                AuthorLink()
            }
            .tint(.blue)
            .navigationTitle(Self.repairTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Закрыть")) { dismiss() } }
            .onDisappear { probe?.cancel() }
            .onAppear { if result == nil { check() } }
            .onChange(of: phase) { _, state in if state == .active { check() } }
            .onChange(of: exporting) { _, shown in if !shown { document = nil } }
            .fileExporter(isPresented: $exporting, document: document, contentType: .data, defaultFilename: "Harness.conf") { outcome in
                document = nil
                switch outcome {
                case .success: note = tr("Файл сохранён. Импортируй его в WireGuard.")
                case .failure: note = tr("Экспорт не завершён. Попробуй сохранить на iPhone.")
                }
            }
        }
    }
}
