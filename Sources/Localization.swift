import Foundation

enum AppLanguage: String, CaseIterable, Equatable {
    case uz = "uz"
    case ru = "ru"
    case en = "en"

    var nativeName: String {
        switch self {
        case .uz: return "O'zbek"
        case .ru: return "Русский"
        case .en: return "English"
        }
    }
}

enum LKey {
    // Tabs
    case tabMusic, tabTimer, tabSystem, tabSettings
    // Music & Switcher
    case notPlaying, playersHint, lyrics, autoMode, soloMode, playerFallback
    case searchingLyrics, noLyricsFound, synced, plain
    case playAnySongLyrics, checkingProviders, lyricsNotFoundAll
    case adjustOffsetHelp, toggleLyricsHelp, autoModeHelp, soloModeHelp
    // Timer
    case minSuffix, timerDone
    // System & Alerts
    case cpu, memory, freeSuffix, uptimePrefix, recentAlerts, waitingNotifs
    // Transient HUDs
    case audioOutput, driveConnected, driveEjected, openBtn
    case downloadComplete, revealBtn, muteLabel, capsOn, capsOff
    case connected, disconnected, chargingLabel, batteryLabel
    case newMessage, newNotification
    // Settings
    case languageLabel, notifModeLabel, notifFullOnly, notifAllAlerts, notifOff
    case systemIntegration
    case statusFullOSD, statusFullPreview, statusFocusHint, statusGrantNeeded, grantBtn
    case replaceNativeOSD, badgeOn, autoSongToast, autoDismissBanners, hardwareHUDs, compactLyricsNotch
    case testAlert, testSong, testAirPods, testCharge
    // Menu Bar
    case menuOpenClose, menuToggleLyrics, menuLanguage
    case menuSendRealNotif, menuPreviewSong, menuPreviewAirPods, menuTestCharge
    case menuLaunchAtLogin, menuQuit
}

extension AppLanguage {
    func s(_ key: LKey) -> String {
        switch self {
        case .en:
            switch key {
            case .tabMusic: return "Music"
            case .tabTimer: return "Timer"
            case .tabSystem: return "System"
            case .tabSettings: return "Settings"
            case .notPlaying: return "Not Playing"
            case .playersHint: return "Yandex Music, YouTube, Spotify, Apple Music"
            case .lyrics: return "Lyrics"
            case .autoMode: return "Auto"
            case .soloMode: return "Solo"
            case .playerFallback: return "Player"
            case .searchingLyrics: return "Searching 4 lyrics databases..."
            case .noLyricsFound: return "No lyrics found"
            case .synced: return "Synced"
            case .plain: return "Plain"
            case .playAnySongLyrics: return "Play any song to view live synced lyrics."
            case .checkingProviders: return "Checking LRCLIB, NetEase, Kugou, Musixmatch..."
            case .lyricsNotFoundAll: return "Lyrics not found across LRCLIB, NetEase, Kugou, or Musixmatch."
            case .adjustOffsetHelp: return "Adjust sync offset for music video intros"
            case .toggleLyricsHelp: return "Toggle Synced Lyrics"
            case .autoModeHelp: return "Automatically follow the most recently active audio app"
            case .soloModeHelp: return "Pause all other playing apps"
            case .minSuffix: return "min"
            case .timerDone: return "Done"
            case .cpu: return "CPU"
            case .memory: return "Memory"
            case .freeSuffix: return "GB free"
            case .uptimePrefix: return "Up"
            case .recentAlerts: return "Recent Alerts"
            case .waitingNotifs: return "Waiting for incoming notifications..."
            case .audioOutput: return "Audio Output"
            case .driveConnected: return "Drive Connected"
            case .driveEjected: return "Drive Ejected"
            case .openBtn: return "Open"
            case .downloadComplete: return "Download Complete"
            case .revealBtn: return "Reveal"
            case .muteLabel: return "Mute"
            case .capsOn: return "CAPS"
            case .capsOff: return "Off"
            case .connected: return "Connected"
            case .disconnected: return "Disconnected"
            case .chargingLabel: return "Charging"
            case .batteryLabel: return "Battery"
            case .newMessage: return "New message"
            case .newNotification: return "New notification"
            case .languageLabel: return "Language"
            case .notifModeLabel: return "Alerts"
            case .notifFullOnly: return "Full Text"
            case .notifAllAlerts: return "All"
            case .notifOff: return "Off"
            case .systemIntegration: return "System Integration"
            case .statusFullOSD: return "Active · Native OSD Replaced + Full Message Preview"
            case .statusFullPreview: return "Active · Full Message Preview Ready"
            case .statusFocusHint: return "Turn Focus / DND OFF to reveal full message text"
            case .statusGrantNeeded: return "Grant System Override for Full Messages & OSD Blocker"
            case .grantBtn: return "Grant"
            case .replaceNativeOSD: return "Replace macOS Volume & Brightness HUD"
            case .badgeOn: return "ON"
            case .autoSongToast: return "Auto Pop-Up on Song Change"
            case .autoDismissBanners: return "Auto-Hide Native macOS Banners"
            case .hardwareHUDs: return "Hardware & Action HUDs (AirPods, Drives, Caps)"
            case .compactLyricsNotch: return "Compact Live Lyrics Under Notch"
            case .testAlert: return "Alert"
            case .testSong: return "Song"
            case .testAirPods: return "AirPods"
            case .testCharge: return "Charge"
            case .menuOpenClose: return "Open / Close Island"
            case .menuToggleLyrics: return "Toggle Synced Lyrics"
            case .menuLanguage: return "Language"
            case .menuSendRealNotif: return "Send Real macOS Notification"
            case .menuPreviewSong: return "Preview Song Change Toast"
            case .menuPreviewAirPods: return "Preview AirPods Connect"
            case .menuTestCharge: return "Test Charging Flash"
            case .menuLaunchAtLogin: return "Launch at Login"
            case .menuQuit: return "Quit NizomiyIsland"
            }

        case .uz:
            switch key {
            case .tabMusic: return "Musiqa"
            case .tabTimer: return "Taymer"
            case .tabSystem: return "Tizim"
            case .tabSettings: return "Sozlamalar"
            case .notPlaying: return "Ijro etilmayapti"
            case .playersHint: return "Yandex Music, YouTube, Spotify, Apple Music"
            case .lyrics: return "Matn"
            case .autoMode: return "Avto"
            case .soloMode: return "Solo"
            case .playerFallback: return "Pleyer"
            case .searchingLyrics: return "4 ta bazadan matn qidirilmoqda..."
            case .noLyricsFound: return "Qo'shiq matni topilmadi"
            case .synced: return "Sinxron"
            case .plain: return "Oddiy"
            case .playAnySongLyrics: return "Jonli matnni ko'rish uchun istalgan qo'shiqni qo'ying."
            case .checkingProviders: return "LRCLIB, NetEase, Kugou, Musixmatch tekshirilmoqda..."
            case .lyricsNotFoundAll: return "LRCLIB, NetEase, Kugou va Musixmatch bazalarida matn topilmadi."
            case .adjustOffsetHelp: return "Klip kirish qismi uchun vaqtni moslash"
            case .toggleLyricsHelp: return "Qo'shiq matnini ochish / yopish"
            case .autoModeHelp: return "Oxirgi boshlangan audio ilovani avtomatik tanlash"
            case .soloModeHelp: return "Boshqa o'ynayotgan ilovalarni pauza qilish"
            case .minSuffix: return "daq"
            case .timerDone: return "Tayyor"
            case .cpu: return "CPU"
            case .memory: return "Xotira"
            case .freeSuffix: return "GB bo'sh"
            case .uptimePrefix: return "Ishvaqti"
            case .recentAlerts: return "Oxirgi xabarlar"
            case .waitingNotifs: return "Yangi bildirishnomalar kutilmoqda..."
            case .audioOutput: return "Audio chiqish"
            case .driveConnected: return "Disk ulandi"
            case .driveEjected: return "Disk uzildi"
            case .openBtn: return "Ochish"
            case .downloadComplete: return "Yuklash tugadi"
            case .revealBtn: return "Ko'rsatish"
            case .muteLabel: return "Jim"
            case .capsOn: return "CAPS"
            case .capsOff: return "O'chiq"
            case .connected: return "Ulandi"
            case .disconnected: return "Uzildi"
            case .chargingLabel: return "Quvvatlanmoqda"
            case .batteryLabel: return "Batareya"
            case .newMessage: return "Yangi xabar"
            case .newNotification: return "Yangi bildirishnoma"
            case .languageLabel: return "Til"
            case .notifModeLabel: return "Xabarlar"
            case .notifFullOnly: return "To'liq matn"
            case .notifAllAlerts: return "Barchasi"
            case .notifOff: return "O'chiq"
            case .systemIntegration: return "Tizim ruxsatlari"
            case .statusFullOSD: return "Faol · Tizim HUD almashtirildi + To'liq xabar matni"
            case .statusFullPreview: return "Faol · To'liq xabar matni tayyor"
            case .statusFocusHint: return "To'liq matn uchun Focus / Bezovta qilmaslikni o'chiring"
            case .statusGrantNeeded: return "To'liq xabar va tizim HUD uchun ruxsat bering"
            case .grantBtn: return "Ruxsat"
            case .replaceNativeOSD: return "macOS ovoz va yorqinlik oynasini almashtirish"
            case .badgeOn: return "FAOL"
            case .autoSongToast: return "Qo'shiq almashganda avtomatik ko'rsatish"
            case .autoDismissBanners: return "Tizim xabar bannerlarini avtomatik yashirish"
            case .hardwareHUDs: return "Qurilma bildirishnomalari (AirPods, Disk, Caps)"
            case .compactLyricsNotch: return "Cholka ostida jonli qo'shiq matni"
            case .testAlert: return "Xabar"
            case .testSong: return "Qo'shiq"
            case .testAirPods: return "AirPods"
            case .testCharge: return "Zaryad"
            case .menuOpenClose: return "Islandni ochish / yopish"
            case .menuToggleLyrics: return "Qo'shiq matnini ochish"
            case .menuLanguage: return "Til"
            case .menuSendRealNotif: return "Real macOS xabar yuborish"
            case .menuPreviewSong: return "Qo'shiq almashishini sinash"
            case .menuPreviewAirPods: return "AirPods ulanishini sinash"
            case .menuTestCharge: return "Zaryadlashni sinash"
            case .menuLaunchAtLogin: return "Tizim bilan ishga tushirish"
            case .menuQuit: return "NizomiyIsland'dan chiqish"
            }

        case .ru:
            switch key {
            case .tabMusic: return "Музыка"
            case .tabTimer: return "Таймер"
            case .tabSystem: return "Система"
            case .tabSettings: return "Настройки"
            case .notPlaying: return "Не воспроизводится"
            case .playersHint: return "Яндекс Музыка, YouTube, Spotify, Apple Music"
            case .lyrics: return "Текст"
            case .autoMode: return "Авто"
            case .soloMode: return "Соло"
            case .playerFallback: return "Плеер"
            case .searchingLyrics: return "Поиск текста в 4 базах..."
            case .noLyricsFound: return "Текст не найден"
            case .synced: return "Синхр."
            case .plain: return "Обычный"
            case .playAnySongLyrics: return "Включите любую песню для показа текста."
            case .checkingProviders: return "Проверка LRCLIB, NetEase, Kugou, Musixmatch..."
            case .lyricsNotFoundAll: return "Текст не найден в LRCLIB, NetEase, Kugou и Musixmatch."
            case .adjustOffsetHelp: return "Сдвиг синхронизации для клипов с вступлением"
            case .toggleLyricsHelp: return "Показать / скрыть текст песни"
            case .autoModeHelp: return "Автоматически выбирать последний активный плеер"
            case .soloModeHelp: return "Поставить остальные плееры на паузу"
            case .minSuffix: return "мин"
            case .timerDone: return "Готово"
            case .cpu: return "ЦП"
            case .memory: return "Память"
            case .freeSuffix: return "ГБ своб."
            case .uptimePrefix: return "Аптайм"
            case .recentAlerts: return "Последние уведомления"
            case .waitingNotifs: return "Ожидание входящих уведомлений..."
            case .audioOutput: return "Вывод звука"
            case .driveConnected: return "Диск подключён"
            case .driveEjected: return "Диск извлечён"
            case .openBtn: return "Открыть"
            case .downloadComplete: return "Загрузка завершена"
            case .revealBtn: return "Показать"
            case .muteLabel: return "Выкл"
            case .capsOn: return "CAPS"
            case .capsOff: return "Выкл"
            case .connected: return "Подключено"
            case .disconnected: return "Отключено"
            case .chargingLabel: return "Зарядка"
            case .batteryLabel: return "Батарея"
            case .newMessage: return "Новое сообщение"
            case .newNotification: return "Новое уведомление"
            case .languageLabel: return "Язык"
            case .notifModeLabel: return "Уведом."
            case .notifFullOnly: return "Полный текст"
            case .notifAllAlerts: return "Все"
            case .notifOff: return "Выкл"
            case .systemIntegration: return "Системные права"
            case .statusFullOSD: return "Активно · Системный HUD заменён + Полный текст"
            case .statusFullPreview: return "Активно · Полный текст уведомлений готов"
            case .statusFocusHint: return "Отключите Фокус / Не беспокоить для текста сообщений"
            case .statusGrantNeeded: return "Дайте доступ для текста уведомлений и замены HUD"
            case .grantBtn: return "Доступ"
            case .replaceNativeOSD: return "Заменять системный HUD громкости и яркости"
            case .badgeOn: return "ВКЛ"
            case .autoSongToast: return "Показывать карточку при смене трека"
            case .autoDismissBanners: return "Автоскрытие системных баннеров macOS"
            case .hardwareHUDs: return "Системные HUD (AirPods, Диски, Caps)"
            case .compactLyricsNotch: return "Живой текст песни под чёлкой"
            case .testAlert: return "Уведом."
            case .testSong: return "Трек"
            case .testAirPods: return "AirPods"
            case .testCharge: return "Заряд"
            case .menuOpenClose: return "Открыть / закрыть Island"
            case .menuToggleLyrics: return "Показать / скрыть текст"
            case .menuLanguage: return "Язык"
            case .menuSendRealNotif: return "Тест уведомления macOS"
            case .menuPreviewSong: return "Тест смены трека"
            case .menuPreviewAirPods: return "Тест подключения AirPods"
            case .menuTestCharge: return "Тест зарядки"
            case .menuLaunchAtLogin: return "Запускать при входе"
            case .menuQuit: return "Выйти из NizomiyIsland"
            }
        }
    }
}
