[![Harness для iPhone, Windows і Linux](docs/readme.svg)](https://iharness.github.io/Harness-Website/)

<p align="center">
  <a href="https://github.com/iHarness/Harness-Website/releases/latest/download/Harness-Windows-x64.exe"><strong>Windows · .exe</strong></a>　/　
  <a href="https://github.com/iHarness/Harness-Website/releases/latest/download/Harness-Linux-amd64.deb"><strong>Linux · .deb</strong></a>　/　
  <a href="https://github.com/iHarness/Harness-Website/releases/latest"><strong>Усі файли релізу</strong></a>
</p>

**Harness встановлює програми з файлів IPA на iPhone.** У бібліотеці видно, коли закінчиться підпис кожної програми. Найближчу дату можна винести на домашній екран у віджеті.

## Перше встановлення

Підготуй розблокований iPhone, USB-кабель і комп’ютер із Windows x64 або Linux amd64. Окремо завантажувати Harness.ipa не потрібно.

1. **На комп’ютері** відкрий Harness, під’єднай iPhone і підтвердь довіру. Увійди у свій обліковий запис Apple та натисни **Встановити Harness на iPhone**.
2. **На iPhone** відкрий Harness. Звір код на двох екранах і підтвердь на ПК, лише якщо це твій iPhone. Після збереження сполучення й ключа підпису заверши вхід на телефоні. Пароль із ПК не передається.
3. **Від’єднай кабель.** Увімкни налаштований VPN, натисни **Додати IPA**, вибери файл і натисни **Встановити на iPhone**.

Якщо пропустив перше налаштування, натисни **Налаштувати** на комп’ютері й **Налаштування → Налаштувати з ПК** на iPhone. Для вже підключених пристроїв залишаються окремі ручні дії.

[Покрокова інструкція](GUIDE.md) · [Повідомити про помилку приватно](https://iharness.github.io/Harness-Website/report.html)

## Після встановлення

| Що хочеш зробити | Де це знайти |
| --- | --- |
| Знайти програму або попередню версію | **Каталог** → пошук або категорія → назва → **Версії**. Зірочка зберігає програму в обраному |
| Зберегти або відновити бібліотеку | **Налаштування → Копії та сховище**. Вибрані IPA зберігаються цілком. Копія не зашифрована, тримай її у приватному сховищі |
| Захистити доступ до акаунта | **Налаштування → Захист акаунта**. Для керування входом і сертифікатами знадобиться автентифікація iPhone |
| Поновити підпис | **Програми → Оновити** біля назви або **Оновити всі** |
| Перевірити останню спробу | **Налаштування → Підпис програм**. Час наступного запуску залежить від iOS |
| Відкрити поновлення з віджета або Siri | Натисни **Оновити всі** на середньому чи великому віджеті або запусти **Поновити всі** в «Командах». Підтвердь дію в Harness |
| З’ясувати, чому не встановлюється IPA | **Додати IPA → Перевірити та виправити** |
| Продовжити завантаження після паузи | **Додати IPA → Продовжити завантаження** |
| Відкрити файл з іншої програми | **Поділитися → Harness** або збережи IPA у Файли й вибери його в Harness |
| Повторити спробу після помилки | **Додати IPA** → вибери вже завантажений файл |
| Прибрати видалену програму | Потягни список униз або вибери **… → Прибрати зі списку**. Файл IPA залишиться на телефоні |

> [!NOTE]
> Завантажити IPA можна через мобільний інтернет. Для встановлення Harness має з’єднатися зі службами iOS через VPN. Якщо на LTE це не вдається, спробуй Wi-Fi. Поновлення самого Harness ще тестуємо. Якщо він перестав відкриватися або сполучення скинуто, для відновлення може знадобитися ПК.

## Розробка

[Mobile](Mobile) містить застосунок на SwiftUI, віджет і модуль Rust. [Desktop](Desktop) містить інсталятор на Tauri й React. [Збірки GitHub Actions](https://github.com/iHarness/Harness-App/actions) запускаються окремо для телефона і ПК.

<details>
<summary><strong>Перевірити інтерфейс для ПК</strong> · Bun</summary>

З кореня репозиторію виконай

```sh
cd Desktop
bun install --frozen-lockfile
bun test tests/updater.test.ts
bun run build
```

Для створення інсталяторів дивись [desktop.yml](.github/workflows/desktop.yml).

</details>

<details>
<summary><strong>Зібрати IPA</strong> · macOS, Xcode, XcodeGen і Rust</summary>

З кореня репозиторію виконай

```sh
rustup target add aarch64-apple-ios
./Mobile/build.sh
```

Скрипт запускає тести й створює непідписаний IPA. [Перевірки на iPhone](docs/device-test.md) · [Порядок випуску](docs/release.md)

</details>

[План оновлень](ROADMAP.md) · [Підтримати Harness](https://iharness.github.io/Harness-Website/support.html) · [Як долучитися](CONTRIBUTING.md) · [Безпека](SECURITY.md) · [Код сайту](https://github.com/iHarness/Harness-Website)

---

**Harness** від [@smokedevv](https://github.com/smokedevv). Власний код поширюється за [MIT](LICENSE). Для [назви й графіки](BRANDING.md) діють окремі умови. Інсталятор для ПК базується на [iloader](https://github.com/nab138/iloader) від nab138. [Ліцензії сторонніх компонентів](THIRD_PARTY_NOTICES.txt).
