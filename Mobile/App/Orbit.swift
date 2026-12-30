import SwiftUI
import WidgetKit
import BackgroundTasks
import UniformTypeIdentifiers

@main
struct Harness: App {
    init() { InstallProgress.cleanup(); Renewals.reconcile() }
    var body: some Scene { WindowGroup { Dashboard().modifier(AppStyle()) }.backgroundTask(.appRefresh(Renewals.taskID)) { await Renewals.refresh() } }
}

private let mint = Color.accentColor
private let canvasColor = Color(uiColor:.systemGroupedBackground)
private let panel = Color(uiColor:.secondarySystemGroupedBackground)

private extension View {
    @ViewBuilder func actionGlass() -> some View {
        if #available(iOS 26.0, *) { self.glassEffect(.regular.tint(.accentColor).interactive(),in:.capsule) }
        else { self.background(Color.accentColor,in:Capsule()) }
    }
}

struct Dashboard: View {
    @AppStorage(AppLanguage.key) private var language = "system"
    @AppStorage("appearance") private var theme = "system"
    @AppStorage("feedback") private var feedback = "on"
    @State private var checkedIcon = false
    @State private var selectedTab = 0
    @AppStorage("orbitGuide3") var seenGuide = false
    @State private var all = false
    @AppStorage("showRefreshAll") private var shortcut = false
    private var installedApps:[SignedApp] {
        apps.filter { !UserDefaults.standard.bool(forKey:"imported."+$0.id) }
    }
    private func quickAction(_ refresh:Bool) {
        guard !installer, !all, !spotify, renewal == nil, !connection, !help, !picker else { return }
        selectedTab = 0
        reload()
        if refresh { if !installedApps.isEmpty { all = true } }
        else { installer = true }
    }
    @AppStorage("selectedArt") private var art = ""
    @StateObject private var discovery = PairingPorts()
    @State private var refreshing = false
    @State private var hiding: SignedApp?
    @State private var help = false
    @State private var setup = false
    @State private var connection = false
    @State private var renewal: SignedApp?
    @State private var installer = false
    @State private var incoming: URL?
    @State private var spotify = false
    @State private var picker = false
    @State private var copying = false
    @State private var error: String?
    @State private var apps: [SignedApp] = []
    @State private var queue: [URL] = []
    @State private var synced: Date?
    @Environment(\.scenePhase) private var phase
    private let folder = URL.documentsDirectory

    var body: some View {
        TabView(selection:$selectedTab) {
            library.tabItem { Label(tr("Приложения"),systemImage:"square.grid.2x2.fill") }.tag(0)
            NavigationStack {
                CatalogView(apps:apps,spotify:$spotify,installer:$installer,help:$help)
            }.tabItem { Label(tr("Каталог"),systemImage:"square.stack.fill") }.tag(1)
            SettingsView(embedded:true).tabItem { Label(tr("Настройки"),systemImage:"gearshape.fill") }.tag(2)
        }.sensoryFeedback(.selection,trigger:selectedTab) { _,_ in feedback == "on" }
        .id(language)
        .environment(\.locale,Locale(identifier:AppLanguage.resolve(language)))
        .task(id:language) {
            if let shared = Library.shared {
                try? Data(language.utf8).write(to:shared.deletingLastPathComponent().appendingPathComponent("language.txt"),options:.atomic)
            }
            WidgetCenter.shared.reloadAllTimelines()
        }
            .sheet(isPresented:$setup) {
                FirstSetup { proceed in
                    seenGuide = true
                    setup = false
                    if proceed { selectedTab = 2 } else if !FirstSetup.hasPair { help = true }
                }
            }
            .sheet(item:$renewal,onDismiss:reload) { item in
                InstallView(renewal:item.id == "orbit" ? nil : item, batch:item.id == "orbit" ? [item] : []) { renewal = nil; Task { try? await Task.sleep(for:.milliseconds(450)); picker = true } }
            }
            .sheet(isPresented: $installer, onDismiss: { incoming = nil; reload() }) {
                InstallView(incoming:incoming) { installer = false; Task { try? await Task.sleep(for: .milliseconds(450)); picker = true } }
            }
            .sheet(isPresented:$all,onDismiss:reload) {
                InstallView(batch:installedApps) { all = false }
            }
            .sheet(isPresented: $connection) { ConnectionView() }
            .sheet(isPresented: $help, onDismiss: { seenGuide = true }) {
                Guide(hasApps: apps.count > 1, synced: synced != nil, pending: !queue.isEmpty) {
                    help = false
                    Task { try? await Task.sleep(for: .milliseconds(450)); installer = true }
                }
            }
            .sheet(isPresented: $spotify, onDismiss: reload) {
                InstallView(spotify:true) { spotify = false; Task { try? await Task.sleep(for:.milliseconds(450)); picker = true } }
            }
            .onChange(of:shortcut, initial:true) {
                if shortcut { shortcut = false; quickAction(true) }
            }
            .onOpenURL { url in
                if url.scheme == "orbit-library", url.host == "refresh" || url.host == "add" {
                    quickAction(url.host == "refresh")
                    return
                }
                guard url.isFileURL, url.pathExtension.lowercased() == "ipa" else { return }
                Task {
                    do {
                        let saved = try await Task.detached { try LocalFiles.save(url) }.value
                        selectedTab = 0
                        if help { help = false; try? await Task.sleep(for:.milliseconds(500)) }
                        if installer || spotify || all || renewal != nil || connection {
                            error = AppLanguage.choose("IPA сохранён. Открой «Добавить IPA».","IPA збережено. Відкрий «Додати IPA».","IPA saved. Open Add IPA.")
                        } else { incoming = saved; installer = true }
                    } catch { self.error = tr("Выбери файл с расширением .ipa.") }
                }
            }
            .fileImporter(isPresented: $picker, allowedContentTypes: [.item]) { result in
                switch result {
                case .failure(let issue): error = issue.localizedDescription
                case .success(let url): importFile(url)
                }
            }
            .alert("Harness", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(tr("Закрыть")) { error = nil }
            } message: { Text(error ?? "") }
        .task(id:[language] + apps.map { $0.id + String($0.expiry) }) {
            guard !apps.isEmpty else { return }
            Renewals.schedule()
            await Renewals.reminders()
        }
    }

    private var library: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    AnnouncementView()
                    if let first = installedApps.first { Countdown(app:first) }
                    Button { installer = true } label: {
                        Label(copying ? tr("Копирование…") : tr("Добавить IPA"),systemImage:"plus")
                            .font(.headline).foregroundStyle(.white).frame(maxWidth:.infinity).padding(16).actionGlass()
                    }.disabled(copying)
                    if !queue.isEmpty {
                        VStack(alignment: .leading, spacing: 13) {
                            Label(tr("Ждут установки"), systemImage: "cable.connector").font(.headline)
                            Text(tr("Оставь iPhone подключённым к ПК с открытым Harness. Установка начнётся после входа. Старые файлы доступны через «З iPhone»."))
                                .foregroundStyle(.secondary)
                            ForEach(queue, id: \.self) { url in
                                HStack {
                                    Text(UserDefaults.standard.string(forKey: url.lastPathComponent) ?? url.lastPathComponent).lineLimit(2)
                                    Spacer()
                                    Button(tr("Отменить")) {
                                        do { try FileManager.default.removeItem(at: url); reload() }
                                        catch { self.error = error.localizedDescription }
                                    }.foregroundStyle(mint)
                                }
                            }
                        }.padding().background(panel, in: .rect(cornerRadius: 20))
                    }
                    HStack {
                        Text(tr("Мои приложения")).font(.title2.bold())
                        Spacer()
                        if !installedApps.isEmpty { Button(tr("Обновить все")) { all = true }.font(.subheadline.bold()) }
                    }
                    ForEach(apps) { item in
                        AppRow(app:item,renew:{
                            if UserDefaults.standard.bool(forKey:"imported."+item.id) {
                                incoming = LocalFiles.source(id:item.id)
                                installer = true
                            } else { renewal = item }
                        },hide:{ hiding = item })
                    }
                    if let synced {
                        Text(tr("Синхронизация с ПК · ") + DisplayDate.string(synced))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if apps.count <= 1 {
                        Text(tr("После установки здесь появится приложение и кнопка «Обновить»."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !Renewals.records.isEmpty {
                        Button(refreshing ? tr("Проверяем список…") : tr("Сверить список с iPhone")) { Task { await refreshIcons() } }.disabled(refreshing)
                    }
                    AuthorLink()
                }.padding(20)
            }
            .navigationTitle("Harness")
            .toolbar {
                Button { connection = true } label: { Label(tr("Проверить VPN"),systemImage:"network") }
                Button { help = true } label: { Label(tr("Помощь"),systemImage:"questionmark") }
            }
            .background((theme == "oled" ? Color.black : canvasColor).ignoresSafeArea())
            .confirmationDialog(tr("Убрать из списка?"),isPresented:Binding(get:{ hiding != nil },set:{ if !$0 { hiding = nil } }),presenting:hiding) { app in
                Button(tr("Убрать из списка"),role:.destructive) {
                    AppPresence.remove(app.id,manual:true)
                    reload()
                }
                Button(tr("Отмена"),role:.cancel) {}
            } message: { app in Text(tr("Для ")+app.name+tr(" отключатся напоминания и автообновление. Приложение и файл IPA останутся на телефоне.")) }
            .refreshable { reload(); await refreshIcons() }
            .onAppear { reload(); if !seenGuide { if FirstSetup.available { setup = true } else { help = true } }; restoreIcon() }
            .task(id: phase) {
                if phase == .active { restoreIcon() }
                if phase == .active && !installer && !all && renewal == nil && !spotify && !help && !setup {
                    reload()
                    try? await Task.sleep(for:.seconds(1))
                    if !Task.isCancelled && !installer && !all && renewal == nil && !spotify && !setup { await refreshIcons(silent:true) }
                }
                while phase == .active && !Task.isCancelled {
                    reload()
                    try? await Task.sleep(for: .seconds(3))
                }
            }

        }
    }

    private func importFile(_ url: URL) {
        guard url.pathExtension.lowercased() == "ipa" else { error = tr("Выбери файл с расширением .ipa."); return }
        copying = true

        Task {
            defer { copying = false }
            do {
                try await Task.detached {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    try Transfer.enqueue(url, title: url.lastPathComponent)
                }.value
                reload()
            } catch { self.error = error.localizedDescription }
        }
    }

    @MainActor private func refreshIcons(silent:Bool = false) async {
        guard !refreshing, !Renewals.records.isEmpty else { return }
        refreshing = true
        discovery.start()
        defer { refreshing = false; discovery.stop() }
        try? await Task.sleep(for:.seconds(1))
        guard !Task.isCancelled, !installer, !all, renewal == nil, !spotify else { return }
        let ports = discovery.ports.sorted()
        let result = await Task.detached { PhoneBridge.shared.execute(url:nil,ports:ports,background:true,inventory:true) }.value
        reload()
        if result != 0 && !silent { error = tr("Не удалось сверить список. Включи VPN и потяни список вниз. Если приложение уже удалено, нажми «…» рядом с ним и выбери «Убрать из списка».") }
    }
    private func restoreIcon() {
        guard !checkedIcon, phase == .active else { return }
        checkedIcon = true
        let app = UIApplication.shared
        if !UserDefaults.standard.bool(forKey:"iconRecorded") && art.isEmpty {
            art = app.alternateIconName ?? ""
        }
        UserDefaults.standard.set(true,forKey:"iconRecorded")
        guard app.supportsAlternateIcons, (app.alternateIconName ?? "") != art, phase == .active else { return }
        app.setAlternateIconName(art.isEmpty ? nil : art) { _ in }
    }
    private func reload() {
        let manager = FileManager.default
        queue = ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "ipa" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let file = folder.appendingPathComponent("orbit-library.json")
        var list = Renewals.apps
        for index in list.indices where list[index].icon == nil {
            list[index].icon = AppImages.read(list[index].id)
        }
        apps = list.sorted { $0.expiry < $1.expiry }
        synced = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard let shared = Library.shared, let data = try? JSONEncoder().encode(installedApps),
              (try? Data(contentsOf: shared)) != data else { return }
        do {
            try data.write(to: shared, options: .atomic)
            WidgetCenter.shared.reloadAllTimelines()
        } catch { return }
    }
}

struct Countdown: View {
    let app: SignedApp
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(app.deadline.timeIntervalSince(context.date)))
            VStack(alignment: .leading, spacing: 11) {
                Label(tr("Ближайшее обновление"), systemImage: "clock.arrow.circlepath").font(.subheadline.weight(.medium))
                Text(Remaining.display(app.deadline.timeIntervalSince(context.date)))
                    .font(.system(size: 39, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.55).lineLimit(1).foregroundStyle(seconds < 86400 ? Color.yellow : Color.white)
                Text(app.name + "  ·  " + DisplayDate.string(app.deadline)).font(.subheadline)
            }.foregroundStyle(.white)
            .frame(maxWidth:.infinity,alignment:.leading).padding(24)
            .background(LinearGradient(colors:[Color.indigo,Color(red:0.02,green:0.31,blue:0.78)],startPoint:.topLeading,endPoint:.bottomTrailing),in:.rect(cornerRadius:28))
        }
    }
}

struct AppRow: View {
    @AppStorage("selectedArt") private var art = ""
    let app: SignedApp
    let renew: () -> Void
    let hide: () -> Void
    @ViewBuilder private var icon: some View {
            if app.id == "orbit" {
                Image(art.isEmpty ? "Mark" : "Preview" + art).resizable().frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 13))
            } else if let data = app.icon, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 13))
            } else {
                Image(systemName: "app.dashed").font(.title).frame(width: 48, height: 48)
                    .background(panel, in: .rect(cornerRadius: 13))
            }
    }
    private var details: some View {
        VStack(alignment:.leading,spacing:4) {
            Text(app.name).font(.headline).lineLimit(1).truncationMode(.tail)
            if UserDefaults.standard.bool(forKey:"imported."+app.id) {
                Text(AppLanguage.choose("Из копии","З копії","Restored")).font(.caption)
            } else { remaining }
            Text(app.deadline.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Locale(identifier:AppLanguage.current)))).font(.caption2).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
    private var actions: some View {
        HStack(spacing:4) {
            Button(UserDefaults.standard.bool(forKey:"imported."+app.id) ? AppLanguage.choose("Установить","Встановити","Install") : tr("Обновить"),action:renew)
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .font(.subheadline.bold()).lineLimit(1).fixedSize()
                .frame(minHeight:44)
            if app.id != "orbit" {
                Menu {
                    Button(tr("Убрать из списка"),systemImage:"eye.slash",action:hide)
                } label: { Image(systemName:"ellipsis").frame(width:44,height:44) }
                .accessibilityLabel(tr("Действия с приложением ") + app.name)
            }
        }.fixedSize(horizontal:true,vertical:false)
    }
    private var remaining: some View {
        TimelineView(.periodic(from:.now,by:1)) { tick in
            if app.deadline > tick.date {
                Text(Remaining.display(app.deadline.timeIntervalSince(tick.date))).monospacedDigit().foregroundStyle(mint)
            } else { Text(tr("Истёк")).foregroundStyle(.orange) }
        }.font(.caption).lineLimit(1).fixedSize()
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:6) {
                    icon
                    details.frame(width:90,alignment:.leading)
                    Spacer(minLength:0)
                    actions
                }
                VStack(alignment:.leading,spacing:8) {
                    HStack(spacing:10) { icon; details }
                    actions
                }
            }

        }.padding(14).background(panel, in: .rect(cornerRadius: 19))
    }
}
