import SwiftUI
import CryptoKit

struct PhoneRelease: Decodable {
    struct Envelope: Decodable { let message: Data; let signature: Data }
    let version: String
    let build: Int
    let sha256: String
    let size: Int
    static let current = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    static let root = "https://github.com/iHarness/Harness-Website/releases/"
    static let base = URL.applicationSupportDirectory.appendingPathComponent("HarnessUpdates",isDirectory:true)
    static let key = "GSWFaPcm8JQYge5VAcZddAjGkENRlQhggU0hzpLMFNM="
    var folder: URL { Self.base.appendingPathComponent(sha256,isDirectory:true) }
    var file: URL { folder.appendingPathComponent("Harness.seed") }

    static func validate(_ data: Data, publicKey: Data? = Data(base64Encoded:PhoneRelease.key)) throws -> PhoneRelease {
        let envelope = try JSONDecoder().decode(Envelope.self,from:data)
        guard let raw = publicKey,
              try Curve25519.Signing.PublicKey(rawRepresentation:raw).isValidSignature(envelope.signature,for:envelope.message)
        else { throw URLError(.cannotDecodeContentData) }
        let release = try JSONDecoder().decode(Self.self,from:envelope.message)
        guard release.version.range(of:"^[0-9]+[.][0-9]+[.][0-9]+$",options:.regularExpression) != nil,
              release.sha256.count == 64, release.sha256.allSatisfy({ $0.isHexDigit }),
              (1...134217728).contains(release.size) else { throw URLError(.badServerResponse) }
        return release
    }
    @MainActor static func latest() async throws -> (PhoneRelease,Data) {
        for attempt in 0...1 {
            try Task.checkCancellation()
            let url = URL(string:root+"latest/download/ios.json?check="+UUID().uuidString)!
            do {
                let (data,response) = try await URLSession.shared.data(for:URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15))
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 8192 else { throw URLError(.badServerResponse) }
                let release = try validate(data)
                let highest = max(current,UserDefaults.standard.integer(forKey:"highestVerifiedBuild"))
                guard release.build >= highest else { throw URLError(.badServerResponse) }
                UserDefaults.standard.set(release.build,forKey:"highestVerifiedBuild")
                return (release,data)
            } catch {
                if attempt == 1 { throw error }
            }
        }
        throw URLError(.badServerResponse)
    }
    func matches(_ url: URL) throws -> Bool {
        guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize == size else { return false }
        let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        return SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() == sha256
    }
    static func trusted(_ url: URL) -> Bool {
        guard url.lastPathComponent == "Harness.seed",
              url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == base.standardizedFileURL.path,
              let data = try? Data(contentsOf:url.deletingLastPathComponent().appendingPathComponent("ios.json")),
              let release = try? validate(data), release.build > current, release.build >= UserDefaults.standard.integer(forKey:"highestVerifiedBuild"),
              url.path == release.file.path else { return false }
        return (try? release.matches(url)) == true
    }
    static func download() async throws -> URL? {
        let release: PhoneRelease
        let data: Data
        do { (release,data) = try await latest() }
        catch let network as URLError where [.notConnectedToInternet,.networkConnectionLost,.timedOut,.cannotConnectToHost,.cannotFindHost].contains(network.code) {
            // Only reuse a complete, signed, newer seed on a transport failure.
            let folders = (try? FileManager.default.contentsOfDirectory(at:base,includingPropertiesForKeys:nil)) ?? []
            for folder in folders {
                let seed = folder.appendingPathComponent("Harness.seed")
                if trusted(seed) { return seed }
            }
            throw network
        }
        guard release.build > current else { return nil }
        if trusted(release.file) { return release.file }
        let url = URL(string:root+"download/v"+release.version+"/Harness.seed")!
        let (temp,response) = try await URLSession.shared.download(from:url)
        let fm = FileManager.default
        defer { try? fm.removeItem(at:temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, try release.matches(temp) else { throw URLError(.cannotDecodeContentData) }
        try fm.createDirectory(at:release.folder,withIntermediateDirectories:true)
        try data.write(to:release.folder.appendingPathComponent("ios.json"),options:.atomic)
        try Data(contentsOf:temp,options:.mappedIfSafe).write(to:release.file,options:.atomic)
        return release.file
    }
}

struct ReleaseSettings: View {
    @AppStorage("newVersions") var enabled = false
    @AppStorage("autoRefresh") var auto = false
    @State private var note = ""
    @State private var checking = false
    @State private var available = false
    @State private var install = false
    var body: some View {
        Section {
            Toggle(tr("Новые версии Harness"),isOn:$enabled)
            if enabled && !auto { Text(tr("Для фоновой установки включи «Обновлять автоматически».")).font(.footnote) }
            if !note.isEmpty { Text(note).foregroundStyle(.secondary) }
            if available, let own = Library.orbit {
                Button(tr("Установить новую версию")) { install = true }
                    .sheet(isPresented:$install) { InstallView(batch:[own],upgrade:true) { install = false } }
            } else {
                Button(checking ? tr("Проверяем…") : tr("Проверить обновления")) {
                    checking = true
                    Task {
                        defer { checking = false }
                        do {
                            let (latest,_) = try await PhoneRelease.latest()
                            available = latest.build > PhoneRelease.current
                            note = available ? tr("Доступна версия ") + latest.version : tr("Установлена последняя версия")
                            if available && Library.orbit == nil { note = tr("Для обновления нужен действующий профиль Harness.") }
                        } catch { note = tr("Не удалось проверить версию. Проверь интернет и повтори попытку.") }
                    }
                }.disabled(checking)
            }
        } header: { Text("Harness " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")) }
        footer: { Text(tr("При следующем продлении подписи Harness проверит новую версию и попробует установить её. Может потребоваться VPN и подтверждение Apple.")) }
    }
}
