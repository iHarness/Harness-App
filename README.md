# Harness

Установлюй програми з IPA на свій iPhone і стеж за терміном їхнього підпису.

[Сайт](https://iharness.github.io/Harness-Website/) · [Завантаження](https://github.com/iHarness/Harness-Website/releases/latest) · [Інструкція](GUIDE.md) · [Повідомити про помилку](https://iharness.github.io/Harness-Website/report.html)

## Перший запуск

1. Завантаж Harness для Windows x64 або Linux amd64. ПК сам завантажить і перевірить актуальну версію для iPhone.
2. Підключи розблокований iPhone кабелем, підтвердь довіру до комп’ютера й увійди в Harness. Вибери «Встановити Harness на iPhone».
3. У Harness на iPhone відкрий налаштування, вибери мову та ввійди в той самий акаунт. У «Додати IPA» отримай налаштування з ПК через USB. Введи код з екрана iPhone у вікні сполучення на ПК.
4. Увімкни налаштований VPN на телефоні. Вибери «Додати IPA», відкрий файл і натисни «Встановити на iPhone».

Для поновлення підпису натисни «Оновити» біля програми. Якщо видалив її з iPhone, потягни список униз або вибери «…» → «Прибрати зі списку». Збережений IPA залишиться доступним.

Робота через LTE й оновлення самого Harness залежать від доступності служб iOS. Система визначає час запуску фонових завдань. Якщо Harness уже не відкривається або сполучення скинуто, для відновлення може знадобитися комп’ютер. [Перевірки на пристрої](docs/device-test.md)

## Розробка

| Каталог | Що всередині | Як перевірити |
| --- | --- | --- |
| [Mobile](Mobile) | SwiftUI, віджет, модуль Rust | На macOS з Xcode, XcodeGen і Rust для aarch64-apple-ios запусти ./Mobile/build.sh |
| [Desktop](Desktop) | Tauri, React, isideload | У Desktop виконай bun install --frozen-lockfile, bun test tests/updater.test.ts і bun run build |
| [Workflows](.github/workflows) | Збірки для трьох платформ | build.yml для iPhone і desktop.yml для ПК запускаються окремо |

[Порядок випуску](docs/release.md)

Автор [@smokedevv](https://github.com/smokedevv) · [Внески](CONTRIBUTING.md) · [Безпека](SECURITY.md) · [Сторонні компоненти](THIRD_PARTY_NOTICES.txt)

## Ліцензія

Власний код Harness доступний за [ліцензією MIT](LICENSE). Автор — [@smokedevv](https://github.com/smokedevv). Для назви, логотипів та іконок діють [окремі умови](BRANDING.md).

Версія для ПК спирається на [iloader](https://github.com/nab138/iloader) від nab138. Сторонні компоненти зберігають [свої ліцензії](THIRD_PARTY_NOTICES.txt).
