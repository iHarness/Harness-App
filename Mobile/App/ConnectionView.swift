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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var checking = false
    @State private var result: Int32?
    @State private var hasLocal = false
    @State private var manual = false
    @State private var document: ConfigDocument?
    @State private var exporting = false
    @State private var note = ""
    private let local = URL(string: "localdevvpn://enable")!
    private var success: Bool { result == 1 || result == 2 }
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

    private func check() {
        guard !checking && !exporting else { return }
        checking = true
        Task {
            let code = await Task.detached(priority: .userInitiated) {
                (try? ProbeKeys.load().check()) ?? Int32(-3)
            }.value
            result = code
            if !success { hasLocal = UIApplication.shared.canOpenURL(local) }
            else { manual = false; note = "" }
            checking = false
        }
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
                        Button(tr("Проверить ещё раз"), action: check)
                    }
                } header: { Text("iOS " + version + "") }
                footer: { Text(tr("Если связь работает, закрой это окно и нажми «Добавить IPA».")) }

                if !checking && result != nil {
                    if hasLocal && !manual && !success {
                        Section("LocalDevVPN") {
                            Text(tr("Отключи другой VPN. В LocalDevVPN оставь стандартные адреса, разреши подключение и вернись в Harness."))
                            Button(tr("Открыть LocalDevVPN")) { UIApplication.shared.open(local) }
                        }
                    }
                    if !manual && (hasLocal || success) {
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
                AuthorLink()
            }
            .tint(.blue)
            .navigationTitle(tr("Соединение"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Закрыть")) { dismiss() } }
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
