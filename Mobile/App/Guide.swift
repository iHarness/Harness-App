import SwiftUI

struct Guide: View {
    @Environment(\.dismiss) private var dismiss
    let hasApps: Bool
    let synced: Bool
    let pending: Bool
    let pick: () -> Void
    @State private var interactive = true
    @AppStorage("orbitGuideStep") private var index = 0
    private let steps = [
        (tr("Подключи iPhone один раз"), AppLanguage.choose("Подключи кабель и открой Harness. Сверь код на обоих экранах и подтверди на ПК. Если пропустил этот шаг, нажми «Настроить» на ПК и «Настройки» → «Настроить с ПК» на iPhone.","Під’єднай кабель і відкрий Harness. Звір код на обох екранах і підтвердь на ПК. Якщо пропустив цей крок, натисни «Налаштувати» на ПК і «Налаштування» → «Налаштувати з ПК» на iPhone.","Connect the cable and open Harness. Compare the codes and confirm on your computer. If skipped, choose Set up on the computer and Settings → Set up with computer on iPhone.")),
        (tr("Сохрани вход"), tr("На главном экране нажми «Настройки». Введи почту и пароль того же аккаунта Apple, который использовал на ПК. Нажми «Войти и сохранить». Если Apple пришлёт код, введи его на iPhone.")),
        (tr("Выбери приложение"), tr("Включи VPN для Harness. Если ты ещё не настраивал VPN, нажми значок глобуса вверху. Затем нажми «Добавить IPA» → «Выбрать IPA в Файлах». IPA — это файл приложения, который ты сохранил на iPhone.")),
        (tr("Установи"), tr("Нажми «Установить на iPhone». Не закрывай Harness. Дождись сообщения «Приложение установлено». Если Apple попросит код, введи его в Harness.")),
        (tr("Найди приложение"), tr("Выйди на экран «Домой». Проведи пальцем вниз и введи название приложения. Чтобы вынести значок на экран, удерживай его в библиотеке приложений и выбери «На экран Домой».")),
        (tr("Если нет места для сертификата"), tr("Оставь сертификат Harness включённым. Подключи кабель, нажми «Добавить IPA» → «Другие способы и настройки» → «Перенести подпись с ПК». На ПК в «Сполучення з Harness» отметь перенос подписи и введи код. Проверь код в окне подтверждения. После сохранения подписи отключи кабель и повтори установку.")),
        (tr("Проверь срок"), tr("Под названием показана дата, до которой приложение может запускаться. Сначала видны дни, а за сутки до конца появятся часы, минуты и секунды. Для загрузки пропущенных иконок включи VPN и потяни список вниз.")),
        (tr("Обнови заранее"), tr("В «Мои приложения» нажми «Обновить» и подтверди обновление. Если файл не найден, выбери исходный IPA. Не удаляй старое приложение. Нажми «Обновить все», чтобы продлить подпись и самого Harness. Если он закроется, открой снова и проверь дату.")),
        (tr("Добавь виджет"), tr("Удерживай свободное место на экране «Домой». Нажми «Изменить» → «Добавить виджет». Найди Harness, выбери размер и нажми «Добавить виджет».")),
        (tr("В дороге"), tr("Оставь мобильный интернет и VPN включёнными. Если iPhone отклоняет установку, подключись к доступному Wi-Fi и вернись в Harness. Пока идёт отсчёт, повторная подпись не нужна.")),
        (tr("Если установка не удалась"), tr("Проверь мобильный интернет или Wi-Fi, включи VPN для Harness и повтори попытку. Для установки с компьютера подключи кабель и выбери «Добавить IPA» → «Выбрать IPA для установки через ПК»."))
    ]
    var body: some View {
        NavigationStack {
            List {
                Picker(tr("Режим"), selection: $interactive) {
                    Text(tr("По шагам")).tag(true)
                    Text(tr("Весь текст")).tag(false)
                }.pickerStyle(.segmented)
                if interactive {
                    Section {
                        ProgressView(value: Double(index + 1), total: Double(steps.count))
                        Text(steps[index].0).font(.title2.bold())
                        Text(steps[index].1).lineSpacing(4)
                        if index == 2 { Button(tr("Выбрать IPA"), action: pick) }
                        if index == 3 && pending { Label(tr("Файл в очереди"), systemImage: "clock") }
                        if index == 4 && hasApps { Label(tr("Приложения найдены"), systemImage: "checkmark.circle") }
                        if index == 6 && synced { Label(tr("Список синхронизирован"), systemImage: "checkmark.circle") }
                        HStack {
                            Button(tr("Назад")) { index -= 1 }.disabled(index == 0)
                            Spacer()
                            Button(index + 1 == steps.count ? tr("Готово") : tr("Далее")) {
                                if index + 1 == steps.count { index = 0; dismiss() }
                                else { index += 1 }
                            }
                        }.buttonStyle(.bordered)
                    } header: { Text(AppLanguage.choose("Шаг \(index + 1) из \(steps.count)", "Крок \(index + 1) із \(steps.count)", "Step \(index + 1) of \(steps.count)")) }
                } else {
                Section {
                    Text(tr("После первой настройки устанавливай приложения с iPhone. Если понадобится, можно воспользоваться компьютером."))
                }
                ForEach(steps.indices, id: \.self) { index in
                    Section {
                        Text(steps[index].1).font(.body).lineSpacing(4)
                    } header: {
                        Text("\(index + 1). " + steps[index].0).font(.headline).textCase(nil)
                    }
                }
                Button(tr("Перейти к приложениям")) { dismiss() }
            }
                AuthorLink()
            }
            .navigationTitle(tr("Помощь"))
            .toolbar { Button(tr("Готово")) { dismiss() } }
        }
    }
}
