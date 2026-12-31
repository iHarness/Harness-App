import SwiftUI
import CryptoKit

struct PhoneRelease: Decodable {
    struct Envelope: Decodable { let message: Data; let signature: Data }
    let version: String
    let build: Int
    let channel:String?
    static var beta:Bool { UserDefaults.standard.bool(forKey:"betaChannel") }
    static func highKey(_ beta:Bool) -> String { beta ? "highestBetaBuild" : "highestVerifiedBuild" }
    var tag:String { "v"+version+(channel == "beta" ? "-beta."+String(build) : "") }
    let sha256: String
    let size: Int
    static let current = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    static let root = "https://github.com/iHarness/Harness-Website/releases/"
    static let base = URL.applicationSupportDirectory.appendingPathComponent("HarnessUpdates",isDirectory:true)
    static let key = "GSWFaPcm8JQYge5VAcZddAjGkENRlQhggU0hzpLMFNM="
    var folder: URL { Self.base.appendingPathComponent(sha256,isDirectory:true) }
    var file: URL { folder.appendingPathComponent("Harness.seed") }

    static func validate(_ data: Data, publicKey: Data? = Data(base64Encoded:PhoneRelease.key), beta:Bool = false) throws -> PhoneRelease {
        let envelope = try JSONDecoder().decode(Envelope.self,from:data)
        guard let raw = publicKey,
              try Curve25519.Signing.PublicKey(rawRepresentation:raw).isValidSignature(envelope.signature,for:envelope.message)
        else { throw URLError(.cannotDecodeContentData) }
        let release = try JSONDecoder().decode(Self.self,from:envelope.message)
        guard (release.channel ?? "stable") == (beta ? "beta" : "stable"), release.version.range(of:"^[0-9]+[.][0-9]+[.][0-9]+$",options:.regularExpression) != nil,
              release.sha256.count == 64, release.sha256.allSatisfy({ $0.isHexDigit }),
              (1...134217728).contains(release.size) else { throw URLError(.badServerResponse) }
        return release
    }
    @MainActor static func latest() async throws -> (PhoneRelease,Data) {
        let testing = beta
        let feed = testing ? "https://iharness.github.io/Harness-Website/beta.json" : root+"latest/download/ios.json"
        for attempt in 0...1 {
            try Task.checkCancellation()
            let url = URL(string:feed+"?check="+UUID().uuidString)!
            do {
                let (data,response) = try await URLSession.shared.data(for:URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15))
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 8192 else { throw URLError(.badServerResponse) }
                guard beta == testing else { throw CancellationError() }
                if testing && data == Data("null".utf8) { throw URLError(.resourceUnavailable) }
                let release = try validate(data,beta:testing)
                let highest = max(current,UserDefaults.standard.integer(forKey:highKey(testing)))
                guard release.build >= highest else { throw URLError(.badServerResponse) }
                UserDefaults.standard.set(release.build,forKey:highKey(testing))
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
              let release = try? validate(data,beta:beta), release.build > current, release.build >= UserDefaults.standard.integer(forKey:highKey(beta)),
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
        let url = URL(string:root+"download/"+release.tag+"/Harness.seed")!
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
    @AppStorage("betaChannel") private var testing = false
    @AppStorage("newVersions") var enabled = false
    @AppStorage("autoRefresh") var auto = false
    @State private var note = ""
    @State private var checking = false
    @State private var available = false
    @State private var install = false
    var body: some View {
        Section {
            Toggle(AppLanguage.choose("Тестовые версии","Тестові версії","Beta channel"),isOn:$testing)
                .disabled(checking)
                .onChange(of:testing) { available = false; note = "" }
            if testing {
                Text(AppLanguage.choose("Возможны ошибки. Вернуться на стабильный канал можно без понижения версии.","Можливі помилки. Повернення на стабільний канал не знижує версію.","Beta builds may have bugs. Switching back does not downgrade the app.")).font(.footnote)
            }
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
                        } catch let e as URLError where testing && e.code == .resourceUnavailable {
                            note = AppLanguage.choose("Пока нет тестовых версий","Тестових версій поки немає","No beta is available yet")
                        } catch { note = tr("Не удалось проверить версию. Проверь интернет и повтори попытку.") }
                    }
                }.disabled(checking)
            }
        } header: { Text("Harness " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")) }
        footer: { Text(tr("При следующем продлении подписи Harness проверит новую версию и попробует установить её. Может потребоваться VPN и подтверждение Apple.")) }
    }
}

// One lookup and one dismissal for all tabs. Each screen lays out the
// notice in its scroll content, below its own navigation bar.
private struct ReleaseNotice {
    let release: PhoneRelease
    let update: (SignedApp) -> Void
    let later: () -> Void
}

private enum ReleaseNoticeKey: EnvironmentKey {
    static let defaultValue: ReleaseNotice? = nil
}

private extension EnvironmentValues {
    var releaseNotice: ReleaseNotice? {
        get { self[ReleaseNoticeKey.self] }
        set { self[ReleaseNoticeKey.self] = newValue }
    }
}

struct ReleaseMonitor: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @AppStorage("betaChannel") private var beta = false
    @State private var available: PhoneRelease?
    @State private var dismissed: String?
    @State private var install: SignedApp?

    private var notice: ReleaseNotice? {
        guard let release = available, (release.channel == "beta") == beta,
              dismissed != release.tag else { return nil }
        return ReleaseNotice(release:release, update:{ install = $0 },
                             later:{ dismissed = release.tag })
    }

    func body(content: Content) -> some View {
        content.environment(\.releaseNotice, notice)
        .sheet(item:$install) { own in
            InstallView(batch:[own], upgrade:true) { install = nil }
        }
        .task(id: phase == .active ? (beta ? "beta" : "stable") : "inactive") {
            guard phase == .active, install == nil else { return }
            let channel = beta
            do {
                let (release, _) = try await PhoneRelease.latest()
                guard !Task.isCancelled, channel == beta else { return }
                available = release.build > PhoneRelease.current ? release : nil
            } catch {
                if !Task.isCancelled { available = nil }
            }
        }
    }

}

struct ReleaseBanner: View {
    @Environment(\.releaseNotice) private var notice
    var inList = false

    var body: some View {
        if let notice {
            if inList {
                Section {
                    card(notice)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            } else {
                card(notice)
            }
        }
    }

    private func card(_ notice: ReleaseNotice) -> some View {
        VStack(alignment:.leading, spacing:10) {
            Label(tr("Доступна версия ") + "Harness " + notice.release.version,
                  systemImage:"arrow.down.circle.fill")
                .font(.headline)
                .fixedSize(horizontal:false, vertical:true)
            if let own = Library.orbit {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:16) { actions(notice, own) }.fixedSize(horizontal:true, vertical:false)
                    VStack(alignment:.leading, spacing:4) { actions(notice, own) }
                }
            } else {
                Text(tr("Для обновления нужен действующий профиль Harness.")).font(.footnote)
                later(notice)
            }
        }
        .buttonBorderShape(.capsule)
        .frame(maxWidth:.infinity, alignment:.leading)
        .padding(16)
        .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius:20))
    }

    @ViewBuilder private func actions(_ notice: ReleaseNotice, _ own: SignedApp) -> some View {
        Button(tr("Обновить")) { notice.update(own) }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        later(notice)
    }

    private func later(_ notice: ReleaseNotice) -> some View {
        Button(AppLanguage.choose("Позже","Пізніше","Later"), action:notice.later)
            .buttonStyle(.borderless)
            .frame(minHeight:44)
    }
}
