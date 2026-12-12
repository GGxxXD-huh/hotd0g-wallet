# VoidWallet

Автономный iOS-твикер на базе sandbox-эксплоита [`lostfnm/hotd0g`](https://github.com/lostfnm/hotd0g) (iOS 15.0 – 27.3 RC) в минималистичном дизайне с точечными часами (`DotClock`), без джейлбрейка, без ПК и без LocalDevVPN.

## Возможности

- **Apple Wallet (кастомные обложки карт):**
  - Автоматическая индексация карт `.pkpass` в `/private/var/mobile/Library/Passes/Cards` с превью текущей обложки.
  - Выбор фото из галереи, автообрезка под точное разрешение всех фоновых слоёв (`cardBackgroundCombined`, `background`, `diffuse`, `strip`).
  - Автоматическая очистка кэша `.cache` карты + бэкап оригиналов и откат в один тап.
- **Обои `.tendies` (PosterBoard):**
  - Импорт `.tendies` / `.zip`, автоматический поиск контейнера `com.apple.PosterBoard` и распаковка в `PRBPosterExtensionDataStore/<ver>/Extensions/com.apple.WallpaperKit.CollectionsPoster/descriptors/`.
  - Интерактивная подсказка со свайпом и быстрый запуск `PosterBoard`.
- **Темы пинкода `.passthm` (`TelephonyUI-10`):**
  - Поддержка `.passthm` (PNG / CPBitmap) для `/private/var/mobile/Library/Caches/TelephonyUI-10` (`ru`/`en`/`other`, `white.png` + `white-bold.png`) и `LocalAuthenticationUIService`.
  - Автобэкап и откат к стандартным кнопкам.
- **Оформление и диагностика:**
  - Тёмная / светлая / системная тема, 6 акцентных цветов (`Неон`, `Мята`, `Лайм`, `Коралл`, `Небо`, `Роза`), живые точечные часы `DotClock` и полоска дня `DayBar`.
  - Логирование в `Documents/hotd0g_wallet.log`.

## Установка

1. Скачай готовый неподписанный `VoidWallet.ipa` из раздела **[Releases](../../releases)**.
2. Подпиши и установи на iPhone через **Feather**, **SideStore**, **AltStore** или свой сертификат разработчика.

## Сборка из исходников

В репозитории настроен GitHub Actions workflow (`.github/workflows/build.yml`), который автоматически собирает неподписанный `.ipa` на раннере `macos-latest` при каждом пуше в `main`.

## Автор и благодарности

- Автор: **gg** — [Telegram @porvytuz](https://t.me/porvytuz)
- Эксплоит: [`lostfnm/hotd0g`](https://github.com/lostfnm/hotd0g) (GPL-3.0)
