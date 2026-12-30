import SwiftUI
import UniformTypeIdentifiers

private func words(_ ru:String,_ uk:String,_ en:String) -> String { AppLanguage.choose(ru,uk,en) }
private func sizeText(_ bytes:Int64) -> String { ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) }

private struct Inventory {
    var rows:[Backup.Row] = []
    var files:[Backup.File] = []
    var paths:[String:URL] = [:]
    var bytes:Int64 = 0
    var duplicates = 0
    var skipped = 0
    static func scan() -> Inventory {
        var result = Inventory()
        let library = Renewals.apps.filter { $0.id != "orbit" }
        var sources = [URL:String]()
        for url in LocalFiles.list() + (Transfer.saved ? [Transfer.file] : []) {
            guard let f = try? Backup.describe(url) else { result.skipped += 1; continue }
            result.bytes += f.size
            sources[url] = f.digest
            if result.paths[f.digest] != nil { result.duplicates += 1; continue }
            result.paths[f.digest] = url
            result.files.append(f)
        }
        result.rows = library.map { app in
            Backup.Row(id:app.id,name:app.name,expiry:app.expiry,source:Renewals.source(app).flatMap { sources[$0] })
        }
        return result
    }
    func snapshot(_ selected:Set<String>) -> Backup {
        Backup(apps:rows.map { Backup.Row(id:$0.id,name:$0.name,expiry:$0.expiry,source:$0.source.flatMap { selected.contains($0) ? $0 : nil }) },
               settings:Backup.preferences(.standard),files:files.filter { selected.contains($0.digest) })
    }
}

private enum Restore {
    static func apply(_ url:URL, preview:Backup) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:folder) }
        let archive = try Backup.read(url,extract:folder,expected:preview)
        for f in archive.files {
            let saved = try LocalFiles.save(folder.appendingPathComponent(f.digest+".ipa"),asName:f.name)
            guard try Backup.describe(saved).digest == f.digest else { throw Backup.invalid }
        }
        try archive.merge(into:Library.installed,defaults:.standard,existing:Set(Renewals.records.map(\.id)))
    }
}

struct StorageView:View {
    @State private var inventory = Inventory()
    @State private var selected = Set<String>()
    @State private var busy = false
    @State private var picker = false
    @State private var preview:Backup?
    @State private var input:URL?
    @State private var output:URL?
    @State private var message = ""
    @State private var working = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var failure:String { words("Проверь файл и свободное место на iPhone.","Перевір файл і вільне місце на iPhone.","Check the file and available storage.") }

    private func scan() async {
        busy = true
        inventory = await Task.detached { Inventory.scan() }.value
        busy = false
    }
    private func export() {
        busy = true; message = ""
        let url = working.appendingPathComponent("Harness-"+String(UUID().uuidString.prefix(8))+".harness")
        let snapshot = inventory.snapshot(selected)
        let paths = inventory.paths
        Task {
            defer { busy = false }
            do {
                try await Task.detached {
                    try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try snapshot.write(to:url,sources:paths)
                }.value
                output = url
            } catch { message = failure }
        }
    }
    private func restore(_ backup:Backup) {
        guard let input else { return }
        busy = true; message = ""
        Task {
            defer { busy = false }
            do {
                try await Task.detached { try Restore.apply(input,preview:backup) }.value
                preview = nil; output = nil; selected = []
                message = words("Копия восстановлена. Устанавливай IPA из раздела «Добавить IPA».","Копію відновлено. Встановлюй IPA в розділі «Додати IPA».","Restored. Install files from Add IPA.")
                await scan()
            } catch { message = failure }
        }
    }
    private func settingName(_ key:String) -> String {
        switch key {
        case "appearance": return words("Тема","Тема","Theme")
        case "feedback": return words("Отклик","Відгук","Feedback")
        case "accent": return words("Цвет","Колір","Accent")
        case "selectedArt": return tr("Иконка Harness")
        default: return words("Язык","Мова","Language")
        }
    }
    private func summary(_ backup:Backup) -> some View {
        Section(words("Состав копии","Склад копії","Backup contents")) {
            DisclosureGroup(tr("Приложения")+" · "+String(backup.apps.count)) {
                ForEach(backup.apps,id:\.id) { Text($0.name) }
            }
            DisclosureGroup(words("Язык, оформление и отклик","Мова, оформлення й відгук","Language, appearance and feedback")) {
                ForEach(backup.settings.keys.sorted(),id:\.self) { key in
                    LabeledContent(settingName(key),value:backup.settings[key] == "" ? tr("Обычная") : backup.settings[key] ?? "")
                }
            }
            Text("IPA · "+String(backup.files.count)+" · "+sizeText(backup.files.reduce(Int64(0)){$0+$1.size}))
            ForEach(backup.files,id:\.digest) { Text($0.name).font(.caption) }
            Text(words("Без аккаунтов, ключей и сопряжения. Копия не зашифрована. Выбранные IPA сохраняются целиком.","Без акаунтів, ключів і сполучення. Копія незашифрована. Вибрані IPA зберігаються повністю.","No accounts, keys or pairing records. Backups are unencrypted and include selected IPAs in full.")).font(.footnote).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var selection:some View {
        Section {
            LabeledContent(words("Кеш IPA","Кеш IPA","IPA cache"),value:sizeText(inventory.bytes))
            LabeledContent(words("Дубликаты","Дублікати","Duplicates"),value:String(inventory.duplicates))
            if inventory.skipped > 0 { Text(words("Пропущено файлов: ","Пропущено файлів: ","Files skipped: ")+String(inventory.skipped)) }
        }
        Section(words("Добавить в копию","Додати в копію","Include in backup")) {
            ForEach(inventory.files,id:\.digest) { f in
                Toggle(isOn:Binding(get:{ selected.contains(f.digest) },set:{ on in
                    output = nil
                    if on { selected.insert(f.digest) } else { selected.remove(f.digest) }
                })) {
                    VStack(alignment:.leading) {
                        Text(f.name)
                        Text(sizeText(f.size)).font(.caption).foregroundStyle(.secondary)
                        ForEach(inventory.rows.filter { $0.source == f.digest },id:\.id) { app in
                            Label(words("Для обновления ","Для поновлення ","Needed to refresh ")+app.name,systemImage:"arrow.clockwise").font(.caption)
                        }
                    }
                }
            }
        }
    }
    var body:some View {
        List {
            if busy { ProgressView() }
            if !message.isEmpty { Text(message) }
            if let preview {
                summary(preview)
                Text(words("Используй только свои копии. Программы не установятся сами. Настройки будут заменены.","Використовуй лише власні копії. Програми не встановляться самі. Налаштування буде замінено.","Only restore your own files. Apps won’t install automatically. Preferences will be replaced."))
                Button(words("Восстановить","Відновити","Restore")) { restore(preview) }
                Button(tr("Отменить")) { self.preview = nil; input = nil }
            } else {
                Button(words("Открыть копию","Відкрити копію","Open backup")) { picker = true }
                selection
                summary(inventory.snapshot(selected))
                if let output { ShareLink(item:output) { Label(words("Сохранить копию","Зберегти копію","Save backup"),systemImage:"square.and.arrow.up") } }
                else { Button(words("Создать копию","Створити копію","Create backup")) { export() } }
            }
        }.disabled(busy).navigationTitle(words("Данные","Дані","Data"))
        .navigationBarBackButtonHidden(busy)
        .task { await scan() }
        .onDisappear { if !busy { try? FileManager.default.removeItem(at:working) } }
        .fileImporter(isPresented:$picker,allowedContentTypes:[.data]) { result in
            guard let url = try? result.get() else { return }
            message = ""
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do { preview = try Backup.read(url); input = url }
            catch { message = failure }
        }
    }
}
