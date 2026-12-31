import SwiftUI
import WidgetKit
import BackgroundTasks
import UniformTypeIdentifiers

@main
struct Harness: App {
    init() { InstallProgress.cleanup(); Renewals.reconcile() }
    var body: some Scene { WindowGroup { Dashboard().modifier(AppStyle()) }.backgroundTask(.appRefresh(Renewals.taskID)) { await Autopilot.shared.run() } }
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
    @State private var search = ""
    @State private var paired = FirstSetup.hasPair
    @State private var signedIn = SavedAccount.load() != nil
    private func updateReadiness() {
        paired = FirstSetup.hasPair
        signedIn = SavedAccount.load() != nil
    }
    @State private var directPicker = false
    @State private var loginSheet = false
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
    @State private var openLogin = false
    @State private var connection = false
    @State private var renewal: SignedApp?
    @State private var installer = false
    @State private var incoming: URL?
    @ObservedObject private var inbox = IPAInbox.shared
    private var canImport:Bool {
        phase == .active && !installer && !spotify && !all && renewal == nil && !connection &&
        !help && !picker && !directPicker && !loginSheet && !setup
    }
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
            today.tabItem { Label(todayLabel,systemImage:"calendar") }.tag(0)
            NavigationStack {
                CatalogView(apps:apps,spotify:$spotify,installer:$installer,help:$help)
            }.tabItem { Label(tr("Каталог"),systemImage:"square.stack.fill") }.tag(1)
            library.tabItem { Label(tr("Приложения"),systemImage:"square.grid.2x2.fill") }.tag(3)
            SettingsView(embedded:true).tabItem { Label(tr("Настройки"),systemImage:"gearshape.fill") }.tag(2)
        }.sensoryFeedback(.selection,trigger:selectedTab) { _,_ in feedback == "on" }
        .modifier(ReleaseMonitor())
        .id(language)
            .onAppear { reload(); if !seenGuide { if FirstSetup.available { setup = true } else { help = true } }; restoreIcon() }
            .task(id: phase) {
                if phase == .active { restoreIcon(); Autopilot.shared.checkPower() }
                if phase == .active && !installer && !all && renewal == nil && !spotify && !help && !setup && !loginSheet && selectedTab != 2 {
                    reload()
                    try? await Task.sleep(for:.seconds(1))
                    if !Task.isCancelled && !installer && !all && renewal == nil && !spotify && !setup && !loginSheet && selectedTab != 2 { await refreshIcons(silent:true) }
                }
                while phase == .active && !Task.isCancelled {
                    reload()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        .environment(\.locale,Locale(identifier:AppLanguage.resolve(language)))
        .task(id:language) {
            if let shared = Library.shared {
                try? Data(language.utf8).write(to:shared.deletingLastPathComponent().appendingPathComponent("language.txt"),options:.atomic)
            }
            WidgetCenter.shared.reloadAllTimelines()
        }
            .sheet(isPresented:$loginSheet,onDismiss:{ updateReadiness(); reload() }) { SettingsView() }
            .sheet(isPresented:$setup,onDismiss:{ updateReadiness(); if openLogin { openLogin = false; loginSheet = true } }) {
                FirstSetup { proceed in
                    seenGuide = true
                    setup = false
                    if proceed { openLogin = true }
                }
            }
            .sheet(item:$renewal,onDismiss:reload) { item in
                InstallView(renewal:item.id == "orbit" ? nil : item, batch:item.id == "orbit" ? [item] : []) { renewal = nil; Task { try? await Task.sleep(for:.milliseconds(450)); picker = true } }
            }
            .sheet(isPresented: $installer, onDismiss: { incoming = nil; updateReadiness(); reload() }) {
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
            .task(id:canImport ? inbox.item : nil) {
                guard canImport, let url = inbox.item else { return }
                try? await Task.sleep(for:.milliseconds(400))
                guard !Task.isCancelled, canImport, inbox.item == url else { return }
                incoming = url
                inbox.item = nil
                selectedTab = 0
                installer = true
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

    private var todayLabel:String { AppLanguage.choose("Сегодня","Сьогодні","Today") }

    private func shortcutRow(_ title:String, symbol:String, color:Color, action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(spacing:14) {
                Image(systemName:symbol).font(.title3.weight(.medium))
                    .foregroundStyle(color).frame(width:40,height:40)
                    .background(color.opacity(0.13),in:.rect(cornerRadius:13))
                Text(title).font(.body.weight(.medium)).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName:"chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
            }.padding(.horizontal,16).padding(.vertical,12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var today: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    ReleaseBanner()
                    VStack(spacing: 0) {
                        AnnouncementView()
                        if let first = installedApps.first { Countdown(app:first) }
                    }
                    if !paired || !signedIn {
                        VStack(alignment:.leading,spacing:8) {
                            Text(AppLanguage.choose("Заверши настройку","Заверши налаштування","Finish setup")).font(.headline)
                            if !paired && !signedIn {
                                Text(AppLanguage.choose("Подключи свой iPhone кабелем и нажми «Настроить» на ПК.","Під’єднай свій iPhone кабелем і натисни «Налаштувати» на ПК.","Connect your iPhone by USB and choose Set up on the computer."))
                                Button(FirstSetup.title) { setup = true }.buttonStyle(.borderedProminent)
                            } else if !paired {
                                Button(tr("Получить с ПК по USB")) { installer = true }
                            } else {
                                Button(tr("Войти в аккаунт Apple")) { loginSheet = true }.buttonStyle(.borderedProminent)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(20).background(panel,in:.rect(cornerRadius:22))
                    }
                    addButton
                    Text(AppLanguage.choose("Быстрые действия","Швидкі дії","Quick actions")).font(.title2.bold())
                    VStack(spacing:0) {
                        if !installedApps.isEmpty {
                            shortcutRow(tr("Обновить все"),symbol:"arrow.triangle.2.circlepath",color:.blue) { all = true }
                            Divider().padding(.leading,70)
                        }
                        shortcutRow(tr("Выбрать IPA в Файлах"),symbol:"folder.fill",color:.indigo) { directPicker = true }
                        Divider().padding(.leading,70)
                        shortcutRow(ConnectionView.repairTitle,symbol:"network",color:.teal) { connection = true }
                        if !queue.isEmpty {
                            Divider().padding(.leading,70)
                            shortcutRow(tr("Ждут установки") + " · " + String(queue.count),symbol:"clock",color:.orange) { selectedTab = 3 }
                        }
                    }.background(panel,in:.rect(cornerRadius:22))
                    if let next = installedApps.first {
                        Button { selectedTab = 3 } label: {
                            HStack {
                                Text(tr("Мои приложения")).font(.title2.bold()).foregroundStyle(Color.primary)
                                Spacer()
                                Text(String(apps.count))
                                Image(systemName:"chevron.right").font(.footnote.bold())
                            }
                        }
                        AppRow(app:next,renew:{ renewal = next },hide:{ hiding = next },showMenu:false)
                    }
                }.padding(.horizontal,20).padding(.top,8).padding(.bottom,32).frame(maxWidth:680)
            }
            .background((theme == "oled" ? Color.black : canvasColor).ignoresSafeArea())
            .onAppear(perform:updateReadiness)
            .navigationTitle(todayLabel)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    Image("Mark").resizable().frame(width:28,height:28).clipShape(.rect(cornerRadius:7)).frame(width:44,height:44).accessibilityLabel("Harness")
                }
                ToolbarItem(placement:.topBarTrailing) { Button { help = true } label: { Label(tr("Помощь"),systemImage:"questionmark.circle") } }
            }
            .refreshable { reload(); await refreshIcons() }
            .fileImporter(isPresented:$directPicker,allowedContentTypes:[.item]) { result in
                guard case let .success(url) = result else { return }
                copying = true
                Task {
                    defer { copying = false }
                    do {
                        incoming = try await Task.detached { try LocalFiles.save(url) }.value
                        installer = true
                    } catch { self.error = tr("Выбери файл с расширением .ipa.") }
                }
            }
        }
    }

    private var addButton: some View {
                    Button { installer = true } label: {
                        Label(copying ? tr("Копирование…") : tr("Добавить IPA"),systemImage:"plus")
                            .font(.headline).foregroundStyle(.white).frame(maxWidth:.infinity).padding(16).actionGlass()
                    }.disabled(copying)
    }

    private var library: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ReleaseBanner()
                    addButton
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
                        Text(tr("Приложения") + " · " + String(apps.count)).font(.headline).foregroundStyle(.secondary)
                        Spacer()
                        if !installedApps.isEmpty { Button(tr("Обновить все")) { all = true }.font(.subheadline.bold()) }
                    }
                    let visible = Library.search(apps,query:search)
                    if visible.isEmpty && !search.isEmpty {
                        ContentUnavailableView.search(text:search)
                    }
                    ForEach(visible) { item in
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
            .navigationTitle(tr("Мои приложения"))
            .searchable(text:$search)
            .toolbar {
                Button { connection = true } label: { Label(ConnectionView.repairTitle,systemImage:"network") }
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
                Label(AppLanguage.choose("До продления подписи","До поновлення підпису","Next signature renewal"), systemImage: "clock.arrow.circlepath").font(.subheadline.weight(.medium))
                Text(Remaining.display(app.deadline.timeIntervalSince(context.date)))
                    .font(.largeTitle.bold()).monospacedDigit()
                    .minimumScaleFactor(0.55).lineLimit(1).foregroundStyle(seconds < 86400 ? Color.yellow : Color.white)
                Text(app.name + "  ·  " + DisplayDate.string(app.deadline)).font(.subheadline)
            }.foregroundStyle(.white)
            .frame(maxWidth:.infinity,alignment:.leading).padding(24)
            .background {
                LinearGradient(colors:[Color(red:0.12,green:0.21,blue:0.65),Color(red:0.05,green:0.34,blue:0.76)],startPoint:.topLeading,endPoint:.bottomTrailing)
                    .overlay(alignment:.trailing) {
                        Image(systemName:"arrow.triangle.2.circlepath").resizable().scaledToFit()
                            .frame(width:112,height:112).rotationEffect(.degrees(-22))
                            .foregroundStyle(.white.opacity(0.07)).padding(.trailing,14).accessibilityHidden(true)
                    }.clipShape(.rect(cornerRadius:28))
            }.accessibilityElement(children:.combine)
        }
    }
}

struct AppRow: View {
    @AppStorage("selectedArt") private var art = ""
    let app: SignedApp
    let renew: () -> Void
    let hide: () -> Void
    var showMenu = true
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
            if showMenu && app.id != "orbit" {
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
                    details.frame(minWidth:84,maxWidth:.infinity,alignment:.leading)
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
