import SwiftUI

@MainActor final class IPADownloads: ObservableObject {
    static let shared = IPADownloads()
    struct Job: Identifiable {
        let id:Int
        let url:URL
        var token = UUID()
        var bytes:Int64 = 0
        var size:Int64?
        var rate:Double = 0
        var error = ""
        var restart = false
        var checking = false
        var task:Task<Void,Never>?
    }
    @Published private(set) var jobs:[Job] = []
    @Published private(set) var saved:URL?
    private let progress = InstallProgress()

    private init() {
        for index in 0..<3 {
            if let url = try? DirectDownload.Slot(index:index).pending() {
                jobs.append(Job(id:index,url:url))
            }
        }
    }

    func add(_ urls:[URL]) -> Bool {
        let slots = (0..<3).filter { id in !jobs.contains { $0.id == id } }
        guard urls.count <= slots.count, !jobs.contains(where:{ urls.contains($0.url) }) else { return false }
        for (id,url) in zip(slots,urls) {
            jobs.append(Job(id:id,url:url))
            start(id)
        }
        return true
    }

    func remove(_ id:Int) {
        guard let job = jobs.first(where:{$0.id == id}), job.task == nil else { return }
        DirectDownload.Slot(index:id).clear()
        jobs.removeAll { $0.id == id }
    }

    func start(_ id:Int) {
        guard let i = jobs.firstIndex(where:{$0.id == id}), jobs[i].task == nil else { return }
        let slot = DirectDownload.Slot(index:id)
        if jobs[i].restart { slot.clear() }
        let url = jobs[i].url
        let token = UUID()
        jobs[i] = Job(id:id,url:url,token:token)
        jobs[i].task = Task {
            let transfer = DirectDownload(url,slot:slot) { n,size,rate in
                Task { @MainActor in
                    guard let j = self.jobs.firstIndex(where:{$0.token == token}), self.jobs[j].task != nil else { return }
                    if n < 0 { self.jobs[j].checking = true }
                    else {
                        self.jobs[j].bytes = n
                        self.jobs[j].size = size
                        self.jobs[j].rate = rate
                    }
                }
            }
            defer { updateProgress() }
            do {
                let file = try await transfer.run()
                if let host = url.host {
                    let key = "ipa.origin."+file.deletingLastPathComponent().lastPathComponent
                    try? Vault.write(key,Data(host.utf8))
                }
                jobs.removeAll { $0.token == token }
                saved = file
            } catch {
                guard let j = jobs.firstIndex(where:{$0.token == token}) else { return }
                jobs[j].task = nil
                jobs[j].checking = false
                if case DirectDownload.Failure.restart = error {
                    jobs[j].restart = true
                    jobs[j].error = AppLanguage.choose("Файл изменился или сервер не поддерживает продолжение.","Файл змінився або сервер не підтримує продовження.","File changed or server cannot resume.")
                } else if !Task.isCancelled {
                    jobs[j].error = tr("Проверь прямую ссылку на IPA, свободное место и доступ Harness к сотовым данным.")
                }
            }
        }
        updateProgress()
    }
    private func updateProgress() {
        let count = jobs.filter { $0.task != nil }.count
        progress.display(count == 0 ? nil : .init(stage:tr("Загружаем IPA на iPhone")+" · "+String(count),percent:nil))
    }
}

struct DownloadsPanel: View {
    @ObservedObject var downloads:IPADownloads
    @Binding var link:String
    @State private var confirm:[URL] = []
    @State private var problem = ""
    @State private var restart:Int?
    @State private var expanded = false
    var body: some View {
        ForEach(downloads.jobs) { job in
            VStack(alignment:.leading,spacing:8) {
                Text(job.url.host ?? "IPA").font(.headline)
                Text(job.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                if job.checking { ProgressView(tr("Проверяем сохранённый файл")) }
                else if let task = job.task {
                    DownloadMeter(bytes:job.bytes,total:job.size,speed:job.rate)
                    Button(tr("Пауза")) { task.cancel() }
                } else {
                    if !job.error.isEmpty { Text(job.error).foregroundStyle(.orange) }
                    HStack {
                        Button(job.restart ? AppLanguage.choose("Начать заново","Почати заново","Start over") : AppLanguage.choose("Продолжить","Продовжити","Resume")) {
                            if job.restart { restart = job.id } else { downloads.start(job.id) }
                        }
                        Spacer()
                        Button(tr("Удалить"),role:.destructive) { downloads.remove(job.id) }
                    }
                }
            }.buttonStyle(.borderless)
        }
        DisclosureGroup(tr("Скачать IPA по ссылке"),isExpanded:$expanded) {
            Text(AppLanguage.choose("До трёх HTTPS-ссылок, каждая с новой строки.","До трьох HTTPS-посилань, кожне з нового рядка.","Up to three HTTPS links, one per line.")).font(.footnote)
            TextField("https://…",text:$link,axis:.vertical).lineLimit(1...5).textInputAutocapitalization(.never).autocorrectionDisabled()
            IPASlots()
            Text(AppLanguage.choose("Требования к iOS проверим после загрузки.","Вимоги до iOS перевіримо після завантаження.","iOS requirements will be checked after download.")).font(.footnote)
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            Button(tr("Скачать на iPhone")) {
                guard let urls = DownloadPolicy.links(link) else {
                    problem = AppLanguage.choose("Введи до трёх разных HTTPS-ссылок.","Введи до трьох різних HTTPS-посилань.","Enter up to three different HTTPS links.")
                    return
                }
                confirm = urls
            }.disabled(link.isEmpty)
            Text(tr("Скачивание работает без ПК и VPN. Возможен расход мобильного трафика.")).font(.footnote)
        }
        .onAppear { if !link.isEmpty { expanded = true } }
        .onChange(of:link) { _,value in problem = ""; if !value.isEmpty { expanded = true } }
        .alert(AppLanguage.choose("Доверяешь источнику?","Довіряєш джерелу?","Trust this source?"),isPresented:Binding(get:{ !confirm.isEmpty },set:{ if !$0 { confirm = [] } }),presenting:confirm) { urls in
            Button(tr("Скачать на iPhone")) {
                if downloads.add(urls) { link = ""; expanded = false }
                else { problem = AppLanguage.choose("Проверь повторы и свободные места в очереди.","Перевір повтори й вільні місця в черзі.","Check for duplicates or a full queue.") }
            }
            Button(tr("Отменить"),role:.cancel) {}
        } message: { urls in Text(urls.compactMap { $0.host }.joined(separator:"\n")) }
        .alert(AppLanguage.choose("Удалить загруженную часть?","Видалити завантажену частину?","Discard partial download?"),isPresented:Binding(get:{ restart != nil },set:{ if !$0 { restart = nil } }),presenting:restart) { id in
            Button(tr("Отменить"),role:.cancel) {}
            Button(AppLanguage.choose("Начать заново","Почати заново","Start over"),role:.destructive) { downloads.start(id) }
        }
    }
}
