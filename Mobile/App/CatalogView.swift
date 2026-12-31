import SwiftUI

private func labelText(_ ru:String,_ uk:String,_ en:String) -> String { AppLanguage.choose(ru,uk,en) }

struct CatalogView:View {
    let apps:[SignedApp]
    @Binding var spotify:Bool
    @Binding var installer:Bool
    @Binding var help:Bool
    @State private var catalog = Catalog.cached()
    @State private var query = ""
    @State private var category = ""
    @State private var starred = false
    @State private var offline = false
    @State private var loading = false
    @AppStorage("catalogStars") private var stars = ""
    private var favorites:Set<String> { Set(stars.split(separator:"|").map(String.init)) }
    private func favorite(_ id:String) -> Binding<Bool> {
        Binding(get:{ favorites.contains(id) },set:{ value in
            var set = favorites
            if value { set.insert(id) } else { set.remove(id) }
            stars = set.sorted().joined(separator:"|")
        })
    }
    private func matches(_ id:String,_ text:String,_ group:String) -> Bool {
        (!starred || favorites.contains(id)) && (category.isEmpty || category == group) &&
        (query.isEmpty || text.localizedCaseInsensitiveContains(query))
    }
    private func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            catalog = try await Catalog.load()
            if !groups.contains(category) { category = "" }
            offline = false
        } catch { offline = true }
    }
    private var groups:[String] { Set((catalog?.items.map(\.category) ?? []) + ["Music"]).sorted() }
    private func groupName(_ group:String) -> String {
        switch group {
        case "Music": return labelText("Музыка","Музика","Music")
        case "Utilities": return labelText("Утилиты","Утиліти","Utilities")
        default: return group
        }
    }
    var body:some View {
        List {
            ReleaseBanner(inList:true)
            Section {
                Button { installer = true } label: { Label(tr("Добавить IPA"),systemImage:"plus.circle.fill") }
                HStack {
                    Picker(labelText("Категория","Категорія","Category"),selection:$category) {
                        Text(labelText("Все","Усі","All")).tag("")
                        ForEach(groups,id:\.self) { Text(groupName($0)).tag($0) }
                    }.labelsHidden()
                    Spacer()
                    Toggle(isOn:$starred) {
                        Label(labelText("Избранное","Обране","Favorites"),systemImage:starred ? "star.fill" : "star")
                    }.toggleStyle(.button)
                }
                if loading { ProgressView() }
                if offline {
                    Button { Task { await refresh() } } label: {
                        Label(catalog == nil ? labelText("Загрузить каталог снова","Завантажити каталог знову","Retry catalog download") :
                                labelText("Сохранённый каталог · повторить","Збережений каталог · повторити","Saved catalog · retry"),systemImage:"arrow.clockwise")
                    }
                }
            }
            let items = (catalog?.items ?? []).filter { matches($0.id,$0.name+" "+$0.author+" "+$0.summary,$0.category) }
            let music = matches("spotify","Spotify Reincarnated","Music")
            if music || !items.isEmpty {
                Section(tr("Приложения")) {
                    ForEach(items) { item in
                        NavigationLink {
                            CatalogDetail(item:item,installed:item.installed(in:apps),star:favorite(item.id))
                        } label: {
                            VStack(alignment:.leading,spacing:5) {
                                Text(item.name).font(.headline)
                                Text(item.author + " · " + groupName(item.category)).font(.caption).foregroundStyle(.secondary)
                                if let current = item.installed(in:apps), let next = item.versions.first, current.id != next.id {
                                    Text(labelText("Новая версия ","Нова версія ","New version ") + next.version).font(.subheadline.bold()).foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                    if music {
                        HStack {
                            Button("Spotify Reincarnated · 7.5.1") { spotify = true }.buttonStyle(.borderless)
                            Spacer()
                            StarButton(star:favorite("spotify"))
                        }
                    }
                }
            } else if !loading { Text(labelText("Ничего не найдено","Нічого не знайдено","No matches")).foregroundStyle(.secondary) }
            Button(tr("Как установить приложение")) { help = true }
            AuthorLink()
        }.navigationTitle(tr("Каталог")).searchable(text:$query)
        .task { await refresh() }.refreshable { await refresh() }
    }
}

private struct StarButton:View {
    @Binding var star:Bool
    var body:some View {
        Button { star.toggle() } label: { Image(systemName:star ? "star.fill" : "star") }
            .buttonStyle(.borderless).accessibilityLabel(labelText("Избранное","Обране","Favorites"))
            .accessibilityValue(star ? "✓" : "–")
    }
}

private struct CatalogDetail:View {
    let item:Catalog.Item
    let installed:Catalog.Release?
    @Binding var star:Bool
    @State private var pending:Catalog.Release?
    @State private var loading:String?
    @State private var problem = false
    @State private var file:URL?
    @State private var show = false
    @State private var download:Task<Void,Never>?
    private func fetch(_ release:Catalog.Release) {
        guard loading == nil else { return }
        loading = release.id
        problem = false
        download = Task {
            defer { loading = nil; download = nil }
            do {
                file = try await release.download()
                try Task.checkCancellation()
                show = true
            } catch { problem = !Task.isCancelled }
        }
    }
    var body:some View {
        List {
            Section {
                Text(item.summary)
                Link(item.author+" · "+item.repo,destination:item.source)
                if let installed { Text(labelText("Установлено ","Встановлено ","Installed ")+installed.version) }
            }
            if !item.screenshots.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(item.screenshots,id:\.self) { url in
                            AsyncImage(url:url) { image in image.resizable().scaledToFit() }
                            placeholder: { Image(systemName:"photo") }
                            .frame(width:148,height:285).clipShape(RoundedRectangle(cornerRadius:18))
                        }
                    }
                }
            }
            if problem { Text(labelText("Не удалось загрузить или проверить IPA. Попробуй снова.","Не вдалося завантажити або перевірити IPA. Спробуй ще раз.","Download or verification failed. Try again.")).foregroundStyle(.orange) }
            Section(labelText("Версии","Версії","Versions")) {
                ForEach(item.versions) { release in
                    VStack(alignment:.leading,spacing:8) {
                        Text("v"+release.version+" · iOS "+release.minimum+"+").bold()
                        Text(release.notes).font(.subheadline)
                        Text(ByteCountFormatter.string(fromByteCount:Int64(release.size),countStyle:.file)).foregroundStyle(.secondary)
                        if loading == release.id {
                            ProgressView()
                            Button(tr("Отменить")) { download?.cancel() }
                        } else if release.compatible {
                            Button(labelText("Скачать IPA","Завантажити IPA","Download IPA")) {
                                if release.id == item.versions.first?.id { fetch(release) } else { pending = release }
                            }.disabled(loading != nil)
                        } else { Text(labelText("Обнови iOS","Онови iOS","Update iOS")).foregroundStyle(.orange) }
                    }
                }
            }
        }.navigationTitle(item.name)
        .toolbar { StarButton(star:$star) }
        .onDisappear { if !show { download?.cancel() } }
        .alert(labelText("Старая версия может не прочитать твои данные. Сохрани копию.","Стара версія може не прочитати твої дані. Збережи копію.","An older version may not read your data. Make a backup first."),isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),presenting:pending) { release in
            Button(labelText("Продолжить","Продовжити","Continue")) { fetch(release) }
            Button(tr("Отменить"),role:.cancel) {}
        }
        .sheet(isPresented:$show,onDismiss:{ file = nil }) {
            InstallView(incoming:file) { show = false }
        }
    }
}
