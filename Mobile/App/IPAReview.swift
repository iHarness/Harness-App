import SwiftUI

struct IPASlots: View {
    private let estimate: Int? = {
        guard Library.orbit != nil else { return nil }
        let known = Renewals.records.filter {
            !UserDefaults.standard.bool(forKey:"absent."+$0.id) &&
            !UserDefaults.standard.bool(forKey:"imported."+$0.id)
        }
        return DownloadPolicy.freeEstimate(personal:Library.profile["LocalProvision"] as? Bool == true,
                                           installed:Set(known.map(\.id) + ["orbit"]))
    }()

    var body: some View {
        Label(estimate.map { AppLanguage.choose("Свободно до \($0) из 3 мест","Вільно до \($0) з 3 місць","Up to \($0) of 3 slots free") }
              ?? AppLanguage.choose("Свободные места неизвестны","Кількість вільних місць невідома","Available slots unknown"),
              systemImage:"square.grid.2x2")
            .font(.subheadline)
        if estimate != nil {
            Text(AppLanguage.choose("Оценка по библиотеке Harness. Другие приложения могут занимать места.",
                                    "Оцінка за бібліотекою Harness. Інші програми можуть займати місця.",
                                    "Based on the Harness library. Other apps may occupy slots."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct IPAInfo {
    let name, identifier, version: String
    let minimum: String?
    let size: Int64
    static func read(_ url: URL) -> IPAInfo? {
        var bytes = [UInt8](repeating:0,count:4_194_304)
        let count = harness_ipa_info(url.path,&bytes,4_194_304)
        guard count > 0,
              let fields = try? PropertyListSerialization.propertyList(from:Data(bytes.prefix(Int(count))),format:nil) as? [String:Any],
              let id = fields["CFBundleIdentifier"] as? String, !id.isEmpty, id.utf8.count <= 255,
              let executable = fields["CFBundleExecutable"] as? String, !executable.isEmpty,
              let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize else { return nil }
        let name = fields["CFBundleDisplayName"] as? String ?? fields["CFBundleName"] as? String ?? executable
        let version = fields["CFBundleShortVersionString"] as? String ?? fields["CFBundleVersion"] as? String ?? "—"
        return IPAInfo(name:String(name.prefix(100)), identifier:id,version:String(version.prefix(40)),
                       minimum:fields["MinimumOSVersion"] as? String,size:Int64(size))
    }
}

struct IPAReview: View {
    let file:URL
    let source:String?
    let ready:Bool
    var expected:Catalog.Release? = nil
    let install:()->Void
    @State private var info:IPAInfo?
    @State private var loaded = false
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if let info {
                let compatible = DownloadPolicy.compatible(info.minimum)
                VStack(alignment:.leading,spacing:6) {
                    Text(info.name).font(.headline)
                    Text(info.identifier).font(.caption).foregroundStyle(.secondary)
                    Text("v"+info.version+" · "+ByteCountFormatter.string(fromByteCount:info.size,countStyle:.file))
                    Label(source ?? AppLanguage.choose("Файл на iPhone","Файл на iPhone","File on iPhone"),systemImage:source == nil ? "doc" : "globe")
                    if let compatible, let minimum = info.minimum {
                        Label("iOS "+minimum+"+ · "+(compatible ? AppLanguage.choose("Версия iOS подходит","Версія iOS підходить","iOS version meets minimum") : AppLanguage.choose("Обнови iOS","Онови iOS","Update iOS")),
                              systemImage:compatible ? "checkmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(compatible ? Color.green : Color.orange)
                    } else { Text(AppLanguage.choose("Версия iOS не указана","Вимоги до iOS невідомі","iOS requirement unknown")) }
                }.font(.subheadline)
                if let expected, expected.size != Int(info.size) || expected.version != info.version || expected.minimum != info.minimum {
                    Text(AppLanguage.choose("Данные каталога отличаются. Выше указаны данные из IPA.","Дані каталогу відрізняються. Вище вказані дані з IPA.","Catalog details differ. The values above come from the IPA.")).foregroundStyle(.orange)
                }
                IPASlots()
                if ready { Button(tr("Установить на iPhone"),action:install).font(.headline).buttonStyle(.borderedProminent).disabled(compatible == false) }
            } else if loaded {
                Text(AppLanguage.choose("Не удалось прочитать IPA. Выбери другой файл.","Не вдалося прочитати IPA. Вибери інший файл.","Could not read this IPA. Choose another file.")).foregroundStyle(.orange)
            } else { ProgressView(tr("Проверяем файл приложения")) }
        }
        .task(id:file) {
            let url = file
            let result = await Task.detached { IPAInfo.read(url) }.value
            guard !Task.isCancelled else { return }
            info = result
            loaded = true
        }
    }
}
