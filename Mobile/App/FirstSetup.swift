import SwiftUI
import CryptoKit

struct FirstSetup: View {
    let finish: (Bool) -> Void
    @State private var code = ""
    @State private var complete = false
    @State private var failed = false
    @State private var attempt = 0
    private static let hintKey = "setup.email"
    static var hint: String { (try? Vault.read(hintKey)).flatMap { String(data:$0,encoding:.utf8) } ?? "" }
    static var hasPair: Bool { (try? Vault.read(Vault.pairing)) != nil }
    static var available: Bool {
        do { return try Vault.read(Vault.pairing) == nil && Vault.read(SavedAccount.key) == nil }
        catch { return false }
    }
    static func clearHint(after account: SavedAccount) {
        let previous = hint
        if !previous.isEmpty {
            let old = SavedAccount(email:previous,password:"")
            if old.importID != account.importID { _ = Vault.remove(old.importID) }
            _ = Vault.remove(hintKey)
        }
    }
    static var title: String { AppLanguage.choose("Настроить с ПК","Налаштувати з ПК","Set up with computer") }
    private static let folder = URL.documentsDirectory
    private static let request = folder.appendingPathComponent("HarnessSetup.pub")
    private static let response = folder.appendingPathComponent("HarnessSetup.box")
    private static let receipt = folder.appendingPathComponent("HarnessSetup.ok")

    private static func accept(_ packet: SetupPacket) throws {
        guard available else { throw CocoaError(.fileWriteNoPermission) }
        try Vault.verifyKey(packet.key)
        let account = SavedAccount(email:packet.email,password:"")
        let previous = try Vault.read(account.importID)
        guard previous == nil || previous == packet.key.base64EncodedData() else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try Vault.write(account.importID,packet.key.base64EncodedData())
        do {
            try Vault.write(hintKey,Data(packet.email.utf8))
            try Vault.importPair(packet.pair)
        } catch {
            if previous == nil { _ = Vault.remove(account.importID) }
            _ = Vault.remove(hintKey)
            throw error
        }
    }

    private func waitForComputer() async throws {
        guard Self.available else { throw CocoaError(.fileWriteNoPermission) }
        let secret = Curve25519.KeyAgreement.PrivateKey()
        let bytes = secret.publicKey.rawRepresentation
        for url in [Self.response,Self.receipt] { try? FileManager.default.removeItem(at:url) }
        try bytes.write(to:Self.request,options:.atomic)
        defer {
            for url in [Self.request,Self.response] { try? FileManager.default.removeItem(at:url) }
        }
        code = SHA256.hash(data:bytes).prefix(4).map { String(format:"%02X",$0) }.joined()
        let deadline = ContinuousClock.now.advanced(by:.seconds(180))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(500))
            if FileManager.default.fileExists(atPath:Self.response.path) {
                let info = try Self.response.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true,
                      let size = info.fileSize, (61...1500000).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
                let data = try Vault.decrypt(Data(contentsOf:Self.response),secret.rawRepresentation)
                let packet = try SetupPacket.decode(data)
                try Task.checkCancellation()
                try Self.accept(packet)
                complete = true
                try? packet.receipt.write(to:Self.receipt,options:.atomic)
                return
            }
        }
        throw CocoaError(.fileReadUnknown)
    }

    var body: some View {
        let text = { (ru:String, uk:String, en:String) in AppLanguage.choose(ru,uk,en) }
        ScrollView {
            VStack(spacing:24) {
                Image(systemName:complete ? "checkmark.circle.fill" : "cable.connector")
                    .font(.system(size:56)).foregroundStyle(Color.accentColor)
                if complete {
                    Text(text("Кабель можно отключить","Кабель можна від’єднати","You can unplug now")).font(.title.bold())
                    Text(text("Подпись сохранена. Войди в Apple на iPhone и включи VPN для установки программ.","Підпис збережено. Увійди в Apple на iPhone та ввімкни VPN для встановлення програм.","Signing key saved. Sign in to Apple on iPhone and turn on the VPN to install apps."))
                    Button(text("Войти","Увійти","Sign in")) { finish(true) }.buttonStyle(.borderedProminent)
                } else {
                    Text(Self.title).font(.title.bold())
                    if failed {
                        Text(text("Проверь кабель и аккаунт на ПК. Нажми «Настроить» на ПК и повтори здесь. Переустановка не нужна.","Перевір кабель і акаунт на ПК. Натисни «Налаштувати» на ПК та повтори тут. Перевстановлювати не потрібно.","Check the cable and computer account. Choose Set up on your computer and retry here. No reinstall needed."))
                        Button(text("Повторить","Повторити","Retry")) { code = ""; failed = false; attempt += 1 }.buttonStyle(.borderedProminent)
                    } else {
                        Text(text("Оставь кабель подключённым. На своём ПК подтверди перенос подписи и подключения, только если код совпадает.","Залиш кабель під’єднаним. На своєму ПК підтвердь перенесення підпису й сполучення, лише якщо код збігається.","Keep the cable connected. On your own computer, approve the signing key and pairing transfer only if the codes match."))
                        Text(code).font(.largeTitle.monospaced().bold()).minimumScaleFactor(0.6).lineLimit(1)
                        ProgressView()
                    }
                    Button(text("Позже","Пізніше","Later")) { finish(false) }
                }
            }.padding(28).multilineTextAlignment(.center).controlSize(.large)
        }
        .interactiveDismissDisabled()
        .task(id:attempt) {
            guard !complete else { return }
            do { try await waitForComputer() }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}
