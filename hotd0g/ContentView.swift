import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import Combine
import UIKit

struct WalletAsset: Identifiable, Hashable {
    let id: String
    let name: String
    let fullPath: String
    let width: Int
    let height: Int
    let sizeBytes: Int
    let writable: Bool
}

struct WalletCard: Identifiable, Hashable {
    let id: String
    let folderName: String
    let folderPath: String
    let cachePath: String
    let title: String
    let subtitle: String
    let assets: [WalletAsset]
}

final class ConsoleModel: ObservableObject {
    @Published var output: String = ""
    private var started = false
    private let logURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.logURL = docs.appendingPathComponent("hotd0g_wallet.log")
    }

    func start() {
        guard !started else { return }
        started = true
        try? "".write(to: logURL, atomically: true, encoding: .utf8)
        hd_set_logger { [weak self] line in
            DispatchQueue.main.async { self?.append(line ?? "") }
        }
        append("Log file: \(logURL.path)")
    }

    func append(_ line: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(ts)] \(line)\n"
        output.append(entry)
        if let data = entry.data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: logURL)
            }
        }
    }

    func clear() {
        output = ""
        try? "".write(to: logURL, atomically: true, encoding: .utf8)
    }
}

struct ContentView: View {
    @StateObject private var console = ConsoleModel()
    @AppStorage("accent") private var accent = 0
    @AppStorage("mode") private var mode = 1
    @State private var tab = 0

    // Exploit + Wallet state
    @State private var connected = false
    @State private var cards: [WalletCard] = []
    @State private var selectedCardID: String = ""
    @State private var currentCardPreview: UIImage?
    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var croppedPreview: UIImage?
    @State private var walletBanner: String = ""

    // Tendies / PosterBoard state
    @State private var showTendiesImporter = false
    @State private var pickedTendiesURL: URL?
    @State private var tendiesStatus: String = ""
    @State private var showPosterSheet = false
    @State private var tendiesBusy = false

    // Passcode (.passthm + photo editor) state
    @State private var showPassthmImporter = false
    @State private var pickedPassthmURL: URL?
    @State private var parsedPassthmDigits: [Int: Data] = [:]
    @State private var showPassthmEditor = false
    @State private var passcodeStatus: String = ""
    @State private var passcodeDirInfo: String = ""
    @State private var passcodeBusy = false
    @State private var showPasscodeEditor = false

    // Muse container dumper state
    @State private var museDumpStatus: String = ""
    @State private var museDumpBusy: Bool = false

    private var accentColor: Color { Theme.accent(accent) }

    private var selectedCard: WalletCard? {
        cards.first(where: { $0.id == selectedCardID })
    }

    private var backgroundAssets: [WalletAsset] {
        guard let card = selectedCard else { return [] }
        let bgs = card.assets.filter { isBackgroundLayer($0.name) }
        return bgs.isEmpty ? Array(card.assets.prefix(1)) : bgs
    }

    var body: some View {
        TabView(selection: $tab) {
            walletTab
                .tabItem { Label("Карты", systemImage: "creditcard.fill") }
                .tag(0)

            tendiesTab
                .tabItem { Label("Обои", systemImage: "sparkles.rectangle.stack.fill") }
                .tag(1)

            passcodeTab
                .tabItem { Label("Пинкод", systemImage: "lock.fill") }
                .tag(2)

            settingsLogTab
                .tabItem { Label("Система", systemImage: "slider.horizontal.3") }
                .tag(3)
        }
        .background(VoidBackground())
        .onAppear { console.start() }
        .onChange(of: selectedCardID) { _, _ in
            loadCurrentCardPreview()
            recomputePreviewCrop()
        }
        .onChange(of: pickedItem) { _, newItem in
            loadPickedPhoto(newItem)
        }
        .sheet(isPresented: $showTendiesImporter) {
            DocumentPicker { url in
                pickedTendiesURL = url
                tendiesStatus = "Выбран файл: \(url.lastPathComponent)"
                console.append("[Tendies] Selected \(url.lastPathComponent) -> \(url.path)")
            }
        }
        .sheet(isPresented: $showPosterSheet) {
            PosterBoardGuideSheet(accent: accentColor) {
                let r = asDict(hd_open_app("com.apple.PosterBoard"))
                console.append("[PosterBoard] openApplicationWithBundleID -> ok=\(r.bool("ok")) err=\(r["error"] ?? "none")")
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: - Tab 1: Wallet (VoidDiary design + DotClock)

    private var walletTab: some View {
        ZStack(alignment: .top) {
            VoidBackground()
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(Glow(color: accentColor), alignment: .top)
                .clipped()
                .allowsHitTesting(false)

            ScreenScroll(indicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    headerBar(title: "VoidWallet", subtitle: formattedDate())

                    TimelineView(.periodic(from: Date(), by: 15)) { ctx in
                        VStack(alignment: .leading, spacing: 14) {
                            DotClock(time: timeString(ctx.date), color: accentColor)
                            DayBar(progress: dayProgress(ctx.date), color: accentColor)
                        }
                    }
                    .padding(.vertical, 4)

                    SectionLabel("Apple Wallet")
                    VStack(spacing: 12) {
                        PrimaryButton(title: cards.isEmpty ? "Сканировать карты" : "Обновить список карт (\(cards.count))", color: accentColor) {
                            scanWalletCards()
                        }

                        if !walletBanner.isEmpty {
                            Text(walletBanner)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundColor(Theme.ok)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .voidCard()

                    if !cards.isEmpty {
                        SectionLabel("Выбор карты")
                        VStack(alignment: .leading, spacing: 12) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(cards) { card in
                                        let active = card.id == selectedCardID
                                        Button {
                                            selectedCardID = card.id
                                        } label: {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(card.title)
                                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                                    .lineLimit(1)
                                                Text("\(card.assets.count) слоёв PNG")
                                                    .font(.system(size: 11, design: .rounded))
                                                    .foregroundColor(active ? Theme.bg.opacity(0.8) : Theme.dim)
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(active ? accentColor : Theme.cardHi))
                                            .foregroundColor(active ? Theme.bg : Theme.text)
                                        }
                                        .buttonStyle(PressScale())
                                    }
                                }
                            }

                            if let cur = currentCardPreview {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Текущая обложка")
                                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .foregroundColor(Theme.dim)
                                    Image(uiImage: cur)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxHeight: 165)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
                                }
                            }

                            Text("Будут обновлены: \(backgroundAssets.map { "\($0.name)" }.joined(separator: ", "))")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(Theme.dim)
                        }
                        .voidCard()

                        SectionLabel("Новый дизайн карты")
                        VStack(spacing: 12) {
                            PhotosPicker(selection: $pickedItem, matching: .images) {
                                HStack {
                                    Image(systemName: "photo.on.rectangle.angled")
                                    Text(pickedImage == nil ? "Выбрать фото из галереи" : "Выбрать другое фото")
                                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundColor(Theme.dim)
                                }
                                .foregroundColor(Theme.text)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.cardHi))
                            }

                            if let preview = croppedPreview {
                                Image(uiImage: preview)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxHeight: 165)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(accentColor.opacity(0.7), lineWidth: 1.5))
                            }

                            PrimaryButton(
                                title: "Применить на карту + очистить кэш",
                                color: accentColor,
                                disabled: pickedImage == nil || backgroundAssets.isEmpty
                            ) {
                                applyImageToSelectedCard()
                            }

                            Button {
                                restoreSelectedCard()
                            } label: {
                                Text("Откатить оригинал из бэкапа")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundColor(Theme.bad)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(PressScale())
                        }
                        .voidCard()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
    }

    // MARK: - Tab 2: Tendies -> PosterBoard

    private var tendiesTab: some View {
        ZStack(alignment: .top) {
            VoidBackground()
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(Glow(color: Theme.posterBlue), alignment: .top)
                .clipped()
                .allowsHitTesting(false)

            ScreenScroll(indicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    headerBar(title: "Обои", subtitle: "PosterBoard • .tendies")

                    SectionLabel("Установка .tendies")
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Выбери файл .tendies (или .zip), приложение распакует его в PRBPosterExtensionDataStore, затем открой PosterBoard и закрой свайпом.")
                            .font(.system(size: 14, design: .rounded))
                            .foregroundColor(Theme.dim)

                        Button {
                            showTendiesImporter = true
                        } label: {
                            HStack {
                                Image(systemName: "doc.zipper")
                                    .foregroundColor(accentColor)
                                Text(pickedTendiesURL?.lastPathComponent ?? "Выбрать файл .tendies")
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundColor(Theme.dim)
                            }
                            .foregroundColor(Theme.text)
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.cardHi))
                        }
                        .buttonStyle(PressScale())

                        PrimaryButton(
                            title: tendiesBusy ? "Записываю в PosterBoard..." : "Установить .tendies",
                            color: accentColor,
                            disabled: pickedTendiesURL == nil || tendiesBusy
                        ) {
                            installSelectedTendies()
                        }

                        if !tendiesStatus.isEmpty {
                            Text(tendiesStatus)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundColor(Theme.text)
                        }
                    }
                    .voidCard()

                    SectionLabel("Быстрый запуск")
                    VStack(spacing: 12) {
                        PrimaryButton(title: "Открыть PosterBoard", color: Theme.posterBlue, textColor: .white) {
                            showPosterSheet = true
                        }
                        Text("Покажет инструкцию со свайпом и запустит PosterBoard.")
                            .font(.system(size: 12, design: .rounded))
                            .foregroundColor(Theme.dim)
                    }
                    .voidCard()
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
    }

    // MARK: - Tab 3: Passcode (.passthm)

    private var passcodeTab: some View {
        ZStack(alignment: .top) {
            VoidBackground()
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(Glow(color: accentColor), alignment: .top)
                .clipped()
                .allowsHitTesting(false)

            ScreenScroll(indicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    headerBar(title: "Пинкод", subtitle: "TelephonyUI • .passthm")

                    SectionLabel("Проверка кэша кнопок")
                    VStack(alignment: .leading, spacing: 12) {
                        PrimaryButton(title: "Проверить TelephonyUI-*", color: accentColor) {
                            ensureConnected()
                            DispatchQueue.global(qos: .userInitiated).async {
                                let scan = PasscodeThemeInstaller.scanTelephonyUI { line in
                                    DispatchQueue.main.async { console.append(line) }
                                }
                                DispatchQueue.main.async {
                                    if let scan {
                                        passcodeDirInfo = "Найдено: \(scan.dirPath) (\(scan.files.count) .cpbitmap)"
                                    } else {
                                        passcodeDirInfo = "Папка TelephonyUI-* не найдена на этой iOS (см. лог)"
                                    }
                                }
                            }
                        }
                        if !passcodeDirInfo.isEmpty {
                            Text(passcodeDirInfo)
                                .font(.system(size: 12.5, design: .rounded))
                                .foregroundColor(Theme.dim)
                        }
                    }
                    .voidCard()

                    SectionLabel("Редактор пинкода из своего фото")
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Загрузи любое фото, подвинь и приблизь его под 10 кружками пинкода — приложение само нарежет и запишет все кнопки.")
                            .font(.system(size: 13.5, design: .rounded))
                            .foregroundColor(Theme.dim)
                        PrimaryButton(title: "Открыть редактор фото для пинкода", color: accentColor) {
                            showPasscodeEditor = true
                        }
                    }
                    .voidCard()

                    SectionLabel("Установка темы .passthm")
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Выбери файл .passthm (или .zip с картинками цифр 0..9). Оригиналы сохраняются в бэкап перед заменой.")
                            .font(.system(size: 14, design: .rounded))
                            .foregroundColor(Theme.dim)

                        Button {
                            showPassthmImporter = true
                        } label: {
                            HStack {
                                Image(systemName: "lock.square.stack")
                                    .foregroundColor(accentColor)
                                Text(pickedPassthmURL?.lastPathComponent ?? "Выбрать файл .passthm")
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundColor(Theme.dim)
                            }
                            .foregroundColor(Theme.text)
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.cardHi))
                        }
                        .buttonStyle(PressScale())

                        if !parsedPassthmDigits.isEmpty {
                            Button {
                                showPassthmEditor = true
                            } label: {
                                HStack {
                                    Image(systemName: "slider.horizontal.3")
                                        .foregroundColor(accentColor)
                                    Text("Редактировать .passthm (масштаб / щели)")
                                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundColor(Theme.dim)
                                }
                                .foregroundColor(Theme.text)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.cardHi))
                            }
                            .buttonStyle(PressScale())
                        }

                        PrimaryButton(
                            title: passcodeBusy ? "Устанавливаю .passthm..." : "Применить тему пинкода",
                            color: accentColor,
                            disabled: pickedPassthmURL == nil || passcodeBusy
                        ) {
                            installSelectedPassthm()
                        }

                        Button {
                            ensureConnected()
                            DispatchQueue.global(qos: .userInitiated).async {
                                let msg = PasscodeThemeInstaller.restorePasscode { line in
                                    DispatchQueue.main.async { console.append(line) }
                                }
                                DispatchQueue.main.async { passcodeStatus = msg }
                            }
                        } label: {
                            Text("Откатить стандартный пинкод из бэкапа")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(Theme.bad)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(PressScale())

                        if !passcodeStatus.isEmpty {
                            Text(passcodeStatus)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundColor(Theme.text)
                        }
                    }
                    .voidCard()
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .sheet(isPresented: $showPassthmImporter) {
            DocumentPicker { url in
                pickedPassthmURL = url
                console.append("[Passcode] Selected \(url.lastPathComponent) -> \(url.path)")
                switch PasscodeThemeInstaller.parsePassthm(fileURL: url) {
                case .success(let map):
                    parsedPassthmDigits = map
                    passcodeStatus = "Выбран \(url.lastPathComponent) (\(map.count) цифр). Можешь применить сразу или открыть редактор."
                    console.append("[Passcode] Pre-parsed \(map.count) digits: \(map.keys.sorted())")
                case .failure(let err):
                    parsedPassthmDigits = [:]
                    passcodeStatus = err.localizedDescription
                }
            }
        }
        .sheet(isPresented: $showPassthmEditor) {
            PassthmEditorSheet(
                accent: accentColor,
                fileName: pickedPassthmURL?.lastPathComponent ?? ".passthm",
                rawDigits: parsedPassthmDigits
            ) { transformedDigits in
                showPassthmEditor = false
                ensureConnected()
                passcodeBusy = true
                passcodeStatus = "Записываю отредактированный .passthm..."
                DispatchQueue.global(qos: .userInitiated).async {
                    let res = PasscodeThemeInstaller.installDigitImages(transformedDigits, preserveOriginalSize: true) { line in
                        DispatchQueue.main.async { console.append(line) }
                    }
                    DispatchQueue.main.async {
                        passcodeBusy = false
                        passcodeStatus = res.message
                    }
                }
            }
        }
        .sheet(isPresented: $showPasscodeEditor) {
            PasscodePhotoEditorSheet(accent: accentColor) { digitMap in
                showPasscodeEditor = false
                ensureConnected()
                passcodeBusy = true
                passcodeStatus = "Записываю 10 нарезанных кнопок..."
                DispatchQueue.global(qos: .userInitiated).async {
                    let res = PasscodeThemeInstaller.installDigitImages(digitMap) { line in
                        DispatchQueue.main.async { console.append(line) }
                    }
                    DispatchQueue.main.async {
                        passcodeBusy = false
                        passcodeStatus = res.message
                    }
                }
            }
        }
    }

    private func installSelectedPassthm() {
        guard let url = pickedPassthmURL else { return }
        ensureConnected()
        passcodeBusy = true
        passcodeStatus = "Распаковываю и записываю кнопки..."
        DispatchQueue.global(qos: .userInitiated).async {
            let res = PasscodeThemeInstaller.installPassthm(fileURL: url) { line in
                DispatchQueue.main.async { console.append(line) }
            }
            DispatchQueue.main.async {
                passcodeBusy = false
                passcodeStatus = res.message
            }
        }
    }

    // MARK: - Tab 4: Theme + Log

    private var settingsLogTab: some View {
        ZStack(alignment: .top) {
            VoidBackground()
            ScreenScroll(indicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    headerBar(title: "Система", subtitle: "Тема Void • Лог")

                    SectionLabel("Акцентный цвет")
                    HStack(spacing: 12) {
                        ForEach(0..<Theme.accents.count, id: \.self) { i in
                            Button {
                                accent = i
                            } label: {
                                Circle()
                                    .fill(Theme.accents[i].color)
                                    .frame(width: 34, height: 34)
                                    .overlay(
                                        Circle()
                                            .stroke(Theme.text, lineWidth: accent == i ? 2.5 : 0)
                                            .padding(-3)
                                    )
                            }
                            .buttonStyle(PressScale())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .voidCard()

                    SectionLabel("Тема")
                    Picker("Тема", selection: $mode) {
                        Text("Авто").tag(0)
                        Text("Тёмная").tag(1)
                        Text("Светлая").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .voidCard()

                    SectionLabel("Автор")
                    Link(destination: URL(string: "https://t.me/porvytuz")!) {
                        HStack(spacing: 12) {
                            RoundIcon(name: "paperplane.fill")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("gg")
                                    .font(.system(size: 16, weight: .bold, design: .rounded))
                                    .foregroundColor(Theme.text)
                                Text("@porvytuz • Telegram")
                                    .font(.system(size: 12.5, design: .rounded))
                                    .foregroundColor(accentColor)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Theme.dim)
                        }
                        .voidCard(pad: 14)
                    }
                    .buttonStyle(PressScale())

                    SectionLabel("Дамп Muse (com.facebook.hatch)")
                    VStack(alignment: .leading, spacing: 10) {
                        PrimaryButton(
                            title: museDumpBusy ? "Дампим контейнер Muse..." : "Сдампить файлы Muse",
                            color: accentColor,
                            disabled: museDumpBusy
                        ) {
                            dumpMuseContainer()
                        }
                        if !museDumpStatus.isEmpty {
                            Text(museDumpStatus)
                                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                .foregroundColor(Theme.text)
                        }
                    }
                    .voidCard()

                    SectionLabel("Лог (Documents/hotd0g_wallet.log)")
                    VStack(spacing: 10) {
                        ScrollView {
                            Text(console.output.isEmpty ? "Лог пуст" : console.output)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(Theme.text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 260)

                        HStack {
                            Button("Копировать") {
                                UIPasteboard.general.string = console.output
                            }
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            Spacer()
                            Button("Очистить", role: .destructive) {
                                console.clear()
                            }
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                        }
                    }
                    .voidCard()
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
    }

    // MARK: - Header & Clock helpers

    private func headerBar(title: String, subtitle: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(subtitle)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(Theme.dim)
                Text(title)
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundColor(Theme.text)
            }
            Spacer()
            Button {
                tab = 3
            } label: {
                RoundIcon(name: "gearshape.fill")
            }
            .buttonStyle(PressScale())
        }
    }

    private func formattedDate() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "ru_RU")
        df.dateFormat = "EEEE, d MMMM"
        let s = df.string(from: Date())
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private func timeString(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func dayProgress(_ d: Date) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        let mins = Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
        return min(1, max(0, mins / 1440.0))
    }

    // MARK: - Muse Container Dumper (com.facebook.hatch)

    private func dumpMuseContainer() {
        ensureConnected()
        museDumpBusy = true
        museDumpStatus = "Ищу контейнер com.facebook.hatch..."
        DispatchQueue.global(qos: .userInitiated).async {
            let log: (String) -> Void = { line in
                DispatchQueue.main.async { console.append(line) }
            }
            var containerPath: String? = nil
            let appsRoot = "/private/var/mobile/Containers/Data/Application"
            let g = asDict(hd_photos_grant(appsRoot))
            if g.bool("ok"), let resolved = g["url"] as? String, !resolved.isEmpty {
                let entries = asDict(hd_list(resolved))["entries"] as? [[AnyHashable: Any]] ?? []
                log("[MuseDump] Scanning \(entries.count) app containers...")
                for e in entries where e.bool("isDir") {
                    let name = e.str("name")
                    guard !name.isEmpty, name != ".", name != ".." else { continue }
                    let base = resolved + "/" + name
                    let prefCheck = asDict(hd_status(base + "/Library/Preferences/com.facebook.hatch.plist"))
                    let cacheCheck = asDict(hd_status(base + "/Library/Caches/com.facebook.hatch"))
                    if prefCheck.bool("exists") || cacheCheck.bool("exists") {
                        containerPath = base
                        log("[MuseDump] Found com.facebook.hatch via prefs/cache -> \(base)")
                        break
                    }
                    let metaPath = base + "/.com.apple.mobile_container_manager.metadata.plist"
                    let pl = asDict(hd_read_plist(metaPath))
                    if pl.bool("ok"), let dict = pl["plist"] as? [String: Any],
                       let bid = dict["MCMMetadataIdentifier"] as? String,
                       bid == "com.facebook.hatch" {
                        containerPath = base
                        log("[MuseDump] Found com.facebook.hatch via MCM -> \(base)")
                        break
                    }
                }
            }

            if containerPath == nil {
                let hits = hd_search_inodes("com.facebook.hatch") ?? []
                log("[MuseDump] inode fallback hits: \(hits.count)")
                if let first = hits.first {
                    let norm = first.hasPrefix("/private") ? first : "/private" + first
                    if let r = norm.range(of: "/Library/") {
                        let base = String(norm[..<r.lowerBound])
                        let gg = asDict(hd_photos_grant(base))
                        if gg.bool("ok"), let u = gg["url"] as? String, !u.isEmpty {
                            containerPath = u
                        }
                    }
                }
            }

            guard let root = containerPath else {
                DispatchQueue.main.async {
                    museDumpBusy = false
                    museDumpStatus = "Контейнер com.facebook.hatch не найден (см. лог)"
                }
                return
            }

            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let outRoot = docs.appendingPathComponent("muse_dump", isDirectory: true)
            try? FileManager.default.removeItem(at: outRoot)
            try? FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)

            let allowedExts: Set<String> = ["plist", "json", "txt", "log", "xml", "cfg", "conf", "ini", "yaml", "yml"]
            var dumped = 0
            var listed = 0

            func walk(_ dir: String, rel: String, depth: Int) {
                if depth > 3 || dumped >= 150 { return }
                let entries = asDict(hd_list(dir))["entries"] as? [[AnyHashable: Any]] ?? []
                for e in entries {
                    let name = e.str("name")
                    guard !name.isEmpty, name != ".", name != ".." else { continue }
                    let full = dir + "/" + name
                    let subRel = rel.isEmpty ? name : (rel + "/" + name)
                    listed += 1
                    if e.bool("isDir") {
                        walk(full, rel: subRel, depth: depth + 1)
                    } else {
                        let ext = (name as NSString).pathExtension.lowercased()
                        let size = e["size"] as? Int ?? 0
                        if allowedExts.contains(ext) && size > 0 && size <= 2_000_000 && dumped < 150 {
                            let rd = asDict(hd_read(full, 0, UInt64(size)))
                            if rd.bool("ok"), let data = rd["data"] as? Data {
                                let dst = outRoot.appendingPathComponent(subRel)
                                try? FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try? data.write(to: dst)
                                dumped += 1
                                log("[MuseDump] saved \(subRel) (\(data.count) B)")
                            }
                        }
                    }
                }
            }

            for sub in ["Library/Preferences", "Library/Application Support", "Library/Caches", "Documents", "tmp"] {
                walk(root + "/" + sub, rel: sub, depth: 0)
            }

            log("[MuseDump] Done: listed=\(listed), dumped=\(dumped) files to Documents/muse_dump/")
            DispatchQueue.main.async {
                museDumpBusy = false
                museDumpStatus = "Готово: найдено \(listed) объектов, сдамплено \(dumped) конфигов/логов в Documents/muse_dump/"
            }
        }
    }

    // MARK: - Wallet & Tendies logic

    private func ensureConnected() {
        if !connected {
            let r = asDict(hd_connect())
            connected = r.bool("ok")
            console.append("connect: ok=\(connected)")
        }
    }

    private func scanWalletCards() {
        ensureConnected()
        cards = []
        walletBanner = ""

        let cardsPath = "/private/var/mobile/Library/Passes/Cards"
        let grant = asDict(hd_fid_grant(cardsPath))
        let ok = grant.bool("ok")
        let resolved = grant.str("resolved")
        console.append("[Wallet] fid_grant ok=\(ok) resolved=\(resolved) token=\(grant["tokenClass"] ?? "none")")
        guard ok, !resolved.isEmpty else {
            walletBanner = "Нет доступа к Passes/Cards (см. лог)"
            return
        }

        let entries = asDict(hd_list(resolved))["entries"] as? [[AnyHashable: Any]] ?? []
        var found: [WalletCard] = []

        for e in entries where e.bool("isDir") {
            let name = e.str("name")
            guard name.hasSuffix(".pkpass") else { continue }
            let cardPath = resolved + "/" + name
            let baseID = String(name.dropLast(".pkpass".count))
            let cachePath = resolved + "/" + baseID + ".cache"
            let cardEntries = asDict(hd_list(cardPath))["entries"] as? [[AnyHashable: Any]] ?? []

            var title = baseID
            if cardEntries.contains(where: { $0.str("name") == "pass.json" }) {
                let rd = asDict(hd_read(cardPath + "/pass.json", 0, 65536))
                if rd.bool("ok"), let data = rd["data"] as? Data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let org = obj["organizationName"] as? String ?? ""
                    let desc = obj["description"] as? String ?? ""
                    let logo = obj["logoText"] as? String ?? ""
                    let parts = [org, desc, logo].filter { !$0.isEmpty }
                    if !parts.isEmpty { title = parts.joined(separator: " — ") }
                }
            }

            var assets: [WalletAsset] = []
            for ce in cardEntries where !ce.bool("isDir") {
                let fname = ce.str("name")
                guard fname.lowercased().hasSuffix(".png") else { continue }
                let fpath = cardPath + "/" + fname
                let rd = asDict(hd_read(fpath, 0, 32))
                var w = 0, h = 0
                if rd.bool("ok"), let hdr = rd["data"] as? Data, hdr.count >= 24 {
                    (w, h) = parsePNGSize(hdr)
                }
                let st = asDict(hd_status(fpath))
                assets.append(WalletAsset(id: fpath, name: fname, fullPath: fpath, width: w, height: h, sizeBytes: st["size"] as? Int ?? 0, writable: st.bool("writable")))
            }

            assets.sort { a, b in
                let pa = priorityScore(a.name)
                let pb = priorityScore(b.name)
                if pa != pb { return pa > pb }
                return (a.width * a.height) > (b.width * b.height)
            }

            found.append(WalletCard(id: name, folderName: name, folderPath: cardPath, cachePath: cachePath, title: title, subtitle: name, assets: assets))
        }

        cards = found
        if let first = found.first {
            selectedCardID = first.id
            loadCurrentCardPreview()
        }
        walletBanner = "Найдено карт: \(found.count)"
    }

    private func installSelectedTendies() {
        guard let url = pickedTendiesURL else { return }
        ensureConnected()
        tendiesBusy = true
        tendiesStatus = "Распаковываю и записываю..."
        DispatchQueue.global(qos: .userInitiated).async {
            let res = TendiesInstaller.installTendies(fileURL: url) { line in
                DispatchQueue.main.async { console.append(line) }
            }
            DispatchQueue.main.async {
                tendiesBusy = false
                tendiesStatus = res.message
                if res.ok {
                    showPosterSheet = true
                }
            }
        }
    }

    private func isBackgroundLayer(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.contains("~watch") { return false }
        return lower.hasPrefix("cardbackground") || lower.hasPrefix("background") || lower.hasPrefix("diffuse") || lower.hasPrefix("strip")
    }

    private func priorityScore(_ name: String) -> Int {
        let lower = name.lowercased()
        if lower.contains("~watch") { return 1 }
        if lower.contains("cardbackgroundcombined@3x") { return 100 }
        if lower.contains("cardbackgroundcombined@2x") { return 95 }
        if lower.contains("cardbackground") { return 90 }
        if lower.contains("background@3x") { return 85 }
        if lower.contains("background") { return 80 }
        if lower.contains("diffuse@3x") { return 75 }
        if lower.contains("diffuse") { return 70 }
        if lower.contains("strip") { return 60 }
        return 10
    }

    private func loadCurrentCardPreview() {
        currentCardPreview = nil
        guard let firstAsset = backgroundAssets.first else { return }
        let rd = asDict(hd_read(firstAsset.fullPath, 0, 15_000_000))
        if rd.bool("ok"), let data = rd["data"] as? Data, let img = UIImage(data: data) {
            currentCardPreview = img
        }
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = UIImage(data: data) {
                await MainActor.run {
                    pickedImage = img
                    recomputePreviewCrop()
                }
            }
        }
    }

    private func renderCropped(img: UIImage, width: Int, height: Int) -> UIImage? {
        guard width > 0, height > 0 else { return nil }
        let targetSize = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            let scale = max(targetSize.width / img.size.width, targetSize.height / img.size.height)
            let w = img.size.width * scale
            let h = img.size.height * scale
            let x = (targetSize.width - w) / 2.0
            let y = (targetSize.height - h) / 2.0
            img.draw(in: CGRect(x: x, y: y, width: w, height: h))
        }
    }

    private func recomputePreviewCrop() {
        guard let img = pickedImage, let first = backgroundAssets.first else {
            croppedPreview = pickedImage
            return
        }
        croppedPreview = renderCropped(img: img, width: first.width, height: first.height)
    }

    private func backupURL(card: WalletCard, asset: WalletAsset) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(card.folderName)__\(asset.name)")
    }

    private func clearCacheFolder(for card: WalletCard) {
        let entries = asDict(hd_list(card.cachePath))["entries"] as? [[AnyHashable: Any]] ?? []
        var removed = 0
        for e in entries {
            let name = e.str("name")
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            if asDict(hd_remove(card.cachePath + "/" + name)).bool("ok") { removed += 1 }
        }
        console.append("[Cache] Removed \(removed)/\(entries.count) cached items in \(card.cachePath)")
    }

    private func applyImageToSelectedCard() {
        guard let card = selectedCard, let img = pickedImage else { return }
        var okCount = 0
        for asset in backgroundAssets {
            let bURL = backupURL(card: card, asset: asset)
            if !FileManager.default.fileExists(atPath: bURL.path) {
                let rd = asDict(hd_read(asset.fullPath, 0, 15_000_000))
                if rd.bool("ok"), let orig = rd["data"] as? Data {
                    try? orig.write(to: bURL)
                }
            }
            guard let outImg = renderCropped(img: img, width: asset.width, height: asset.height),
                  let png = outImg.pngData() else { continue }
            if asDict(hd_write(asset.fullPath, png)).bool("ok") {
                okCount += 1
            }
        }
        clearCacheFolder(for: card)
        loadCurrentCardPreview()
        walletBanner = "Обновлено слоёв: \(okCount)/\(backgroundAssets.count). Перезагрузи iPhone!"
        console.append("[Wallet] Applied \(okCount) layers to \(card.title)")
    }

    private func restoreSelectedCard() {
        guard let card = selectedCard else { return }
        var restored = 0
        for asset in backgroundAssets {
            let bURL = backupURL(card: card, asset: asset)
            if let orig = try? Data(contentsOf: bURL),
               asDict(hd_write(asset.fullPath, orig)).bool("ok") {
                restored += 1
            }
        }
        clearCacheFolder(for: card)
        loadCurrentCardPreview()
        walletBanner = "Откачено слоёв: \(restored). Перезагрузи iPhone!"
    }

    private func parsePNGSize(_ data: Data) -> (Int, Int) {
        let bytes = [UInt8](data)
        guard bytes.count >= 24,
              bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 else {
            return (0, 0)
        }
        let w = (Int(bytes[16]) << 24) | (Int(bytes[17]) << 16) | (Int(bytes[18]) << 8) | Int(bytes[19])
        let h = (Int(bytes[20]) << 24) | (Int(bytes[21]) << 16) | (Int(bytes[22]) << 8) | Int(bytes[23])
        return (w, h)
    }
}

// MARK: - Interactive PosterBoard Animation Sheet

struct PosterBoardGuideSheet: View {
    let accent: Color
    let onOpenPosterBoard: () -> Void
    @State private var swipeUp = false
    @State private var pulse = false

    var body: some View {
        ZStack {
            VoidBackground()
            VStack(spacing: 20) {
                Capsule()
                    .fill(Theme.line)
                    .frame(width: 42, height: 5)
                    .padding(.top, 10)

                Text("Обои записаны!")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundColor(Theme.text)

                // Interactive animated mini-iPhone demonstrating PosterBoard open -> swipe up close
                ZStack {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(Theme.card)
                        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.line, lineWidth: 2))
                        .frame(width: 140, height: 220)

                    // Simulated PosterBoard card sliding up
                    VStack(spacing: 8) {
                        Text("09:41")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        Text("PosterBoard")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.85))
                    }
                    .frame(width: 120, height: 196)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(LinearGradient(colors: [Theme.posterBlue, accent], startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .scaleEffect(swipeUp ? 0.82 : 1.0)
                    .offset(y: swipeUp ? -32 : 0)
                    .opacity(swipeUp ? 0.35 : 1.0)

                    // Animated swipe-up gesture indicator
                    VStack(spacing: 2) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                        Capsule()
                            .fill(.white)
                            .frame(width: 46, height: 4)
                    }
                    .offset(y: swipeUp ? 30 : 86)
                    .opacity(pulse ? 1 : 0.4)
                }
                .onAppear {
                    withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                        swipeUp = true
                        pulse = true
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Нажми синюю кнопку «Открыть PosterBoard» ниже.")
                    Text("2. Дождись открытия, затем просто свайпни вверх и закрой PosterBoard.")
                    Text("3. Открой экран блокировки / выбор обоев — новые обои появятся в списке!")
                }
                .font(.system(size: 13.5, design: .rounded))
                .foregroundColor(Theme.dim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .voidCard(pad: 14)

                PrimaryButton(title: "Открыть PosterBoard", color: Theme.posterBlue, textColor: .white) {
                    onOpenPosterBoard()
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }
}

// MARK: - Interactive Passcode Photo Editor (3x4 keypad grid with drag & zoom)

struct PasscodePhotoEditorSheet: View {
    let accent: Color
    let onApply: ([Int: Data]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var photoItem: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var seamlessMode: Bool = true

    // Canvas geometry in points (matches iOS lockscreen keypad proportions: 3 cols x 4 rows)
    private let canvasW: CGFloat = 276
    private let canvasH: CGFloat = 368
    private let btnD: CGFloat = 76
    private let gapX: CGFloat = 24
    private let gapY: CGFloat = 18

    private let layout: [(digit: Int, col: Int, row: Int)] = [
        (1, 0, 0), (2, 1, 0), (3, 2, 0),
        (4, 0, 1), (5, 1, 1), (6, 2, 1),
        (7, 0, 2), (8, 1, 2), (9, 2, 2),
        (0, 1, 3)
    ]

    private func centerFor(col: Int, row: Int) -> CGPoint {
        let totalW = btnD * 3 + gapX * 2
        let totalH = btnD * 4 + gapY * 3
        let startX = (canvasW - totalW) / 2 + btnD / 2
        let startY = (canvasH - totalH) / 2 + btnD / 2
        return CGPoint(
            x: startX + CGFloat(col) * (btnD + gapX),
            y: startY + CGFloat(row) * (btnD + gapY)
        )
    }

    var body: some View {
        ZStack {
            VoidBackground()
            VStack(spacing: 16) {
                HStack {
                    Text("Редактор пинкода")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(Theme.text)
                    Spacer()
                    Button("Закрыть") { dismiss() }
                        .foregroundColor(Theme.dim)
                }
                .padding(.top, 14)

                PhotosPicker(selection: $photoItem, matching: .images) {
                    HStack {
                        Image(systemName: "photo.fill")
                        Text(image == nil ? "Выбрать фото из галереи" : "Выбрать другое фото")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.cardHi))
                    .foregroundColor(Theme.text)
                }

                // Interactive preview area
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Theme.card)
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.line, lineWidth: 1))

                    if let img = image {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: canvasW, height: canvasH)
                            .scaleEffect(scale)
                            .offset(offset)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .gesture(
                                DragGesture()
                                    .onChanged { v in
                                        offset = CGSize(width: lastOffset.width + v.translation.width,
                                                        height: lastOffset.height + v.translation.height)
                                    }
                                    .onEnded { _ in lastOffset = offset }
                            )
                    } else {
                        Text("Выбери фото, затем двигай пальцем и крути зум")
                            .font(.system(size: 13, design: .rounded))
                            .foregroundColor(Theme.dim)
                            .multilineTextAlignment(.center)
                            .padding(24)
                    }

                    // Mask outside keypad buttons (circles or seamless full tiles)
                    Canvas { ctx, size in
                        var mask = Path(CGRect(origin: .zero, size: size))
                        let tileW = seamlessMode ? (btnD + gapX) : btnD
                        let tileH = seamlessMode ? (btnD + gapY) : btnD
                        for item in layout {
                            let c = centerFor(col: item.col, row: item.row)
                            let r = CGRect(x: c.x - tileW/2, y: c.y - tileH/2, width: tileW, height: tileH)
                            if seamlessMode {
                                mask.addRect(r)
                            } else {
                                mask.addEllipse(in: r)
                            }
                        }
                        ctx.fill(mask, with: .color(Color.black.opacity(0.62)), style: FillStyle(eoFill: true))
                        for item in layout {
                            let c = centerFor(col: item.col, row: item.row)
                            let r = CGRect(x: c.x - tileW/2, y: c.y - tileH/2, width: tileW, height: tileH)
                            let p = seamlessMode ? Path(r) : Path(ellipseIn: r)
                            ctx.stroke(p, with: .color(Color.white.opacity(0.45)), lineWidth: 1.2)
                        }
                    }
                    .allowsHitTesting(false)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                .frame(width: canvasW, height: canvasH)

                if image != nil {
                    VStack(spacing: 4) {
                        HStack {
                            Text("Масштаб: \(Int(scale * 100))%")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundColor(Theme.dim)
                            Spacer()
                            Button("Сбросить") {
                                scale = 1.0
                                offset = .zero
                                lastOffset = .zero
                            }
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        }
                        Slider(value: $scale, in: 0.6...3.0)
                            .tint(accent)
                        Toggle("Сплошная (без круглой обрезки)", isOn: $seamlessMode)
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundColor(Theme.text)
                            .tint(accent)
                    }
                }

                PrimaryButton(title: "Нарезать и применить на пинкод", color: accent, disabled: image == nil) {
                    if let map = sliceDigits() {
                        onApply(map)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .onChange(of: photoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let uiImg = UIImage(data: data) {
                    await MainActor.run {
                        image = uiImg
                        scale = 1.0
                        offset = .zero
                        lastOffset = .zero
                    }
                }
            }
        }
    }

    private func sliceDigits() -> [Int: Data]? {
        guard let img = image else { return nil }
        let outPx = CGFloat(PasscodeThemeInstaller.defaultButtonPixelSize())
        let pxPerPt = outPx / btnD
        let fullW = canvasW * pxPerPt
        let fullH = canvasH * pxPerPt

        // Render full transformed image onto high-res canvas
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = false
        let fullRenderer = UIGraphicsImageRenderer(size: CGSize(width: fullW, height: fullH), format: fmt)
        let fullCanvas = fullRenderer.image { _ in
            let fillScale = max(fullW / img.size.width, fullH / img.size.height) * scale
            let drawW = img.size.width * fillScale
            let drawH = img.size.height * fillScale
            let drawX = (fullW - drawW) / 2 + offset.width * pxPerPt
            let drawY = (fullH - drawH) / 2 + offset.height * pxPerPt
            img.draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        }

        var result: [Int: Data] = [:]
        let tileW = (seamlessMode ? (btnD + gapX) : btnD) * pxPerPt
        let tileH = (seamlessMode ? (btnD + gapY) : btnD) * pxPerPt
        let tileSize = CGSize(width: tileW, height: tileH)
        for item in layout {
            let c = centerFor(col: item.col, row: item.row)
            let cropX = c.x * pxPerPt - tileW / 2
            let cropY = c.y * pxPerPt - tileH / 2
            let btnRenderer = UIGraphicsImageRenderer(size: tileSize, format: fmt)
            let btnImg = btnRenderer.image { _ in
                if !seamlessMode {
                    UIBezierPath(ovalIn: CGRect(origin: .zero, size: tileSize)).addClip()
                }
                fullCanvas.draw(at: CGPoint(x: -cropX, y: -cropY))
            }
            if let png = btnImg.pngData() {
                result[item.digit] = png
            }
        }
        return result
    }
}

// MARK: - Interactive .passthm Editor (Scale X/Y + Live Keypad Preview)

struct PassthmEditorSheet: View {
    let accent: Color
    let fileName: String
    let rawDigits: [Int: Data]
    let onApply: ([Int: Data]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var scaleX: CGFloat = 1.0
    @State private var scaleY: CGFloat = 1.0
    @State private var lockAspect: Bool = true
    @State private var circularCrop: Bool = false
    @State private var showCircleGuides: Bool = true
    @State private var decodedImages: [Int: UIImage] = [:]

    private let layout: [(digit: Int, col: Int, row: Int)] = [
        (1, 0, 0), (2, 1, 0), (3, 2, 0),
        (4, 0, 1), (5, 1, 1), (6, 2, 1),
        (7, 0, 2), (8, 1, 2), (9, 2, 2),
        (0, 1, 3)
    ]

    private var screenScale: CGFloat { max(1.0, UIScreen.main.scale) }

    // Real iOS keypad geometry in points for this device
    private var realBtnD: CGFloat {
        let w = UIScreen.main.bounds.width
        if w >= 428 { return 84 }
        if w >= 390 { return 78 }
        return 75
    }
    private var realGapX: CGFloat { 24 }
    private var realGapY: CGFloat { 18 }

    private let previewScale: CGFloat = 0.80

    private var canvasW: CGFloat { (realBtnD * 3 + realGapX * 2 + 28) * previewScale }
    private var canvasH: CGFloat { (realBtnD * 4 + realGapY * 3 + 28) * previewScale }

    private func centerFor(col: Int, row: Int) -> CGPoint {
        let btn = realBtnD * previewScale
        let gx = realGapX * previewScale
        let gy = realGapY * previewScale
        let totalW = btn * 3 + gx * 2
        let totalH = btn * 4 + gy * 3
        let startX = (canvasW - totalW) / 2 + btn / 2
        let startY = (canvasH - totalH) / 2 + btn / 2
        return CGPoint(
            x: startX + CGFloat(col) * (btn + gx),
            y: startY + CGFloat(row) * (btn + gy)
        )
    }

    var body: some View {
        ZStack {
            VoidBackground()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Редактор .passthm")
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                .foregroundColor(Theme.text)
                            Text(fileName)
                                .font(.system(size: 12, design: .rounded))
                                .foregroundColor(Theme.dim)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("Закрыть") { dismiss() }
                            .foregroundColor(Theme.dim)
                    }
                    .padding(.top, 14)

                    // Live keypad preview matching real TelephonyUI-10 pixel-to-pt sizing
                    ZStack {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(Color(white: 0.16))
                            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.line, lineWidth: 1))

                        // Draw button circle guides behind
                        if showCircleGuides {
                            ForEach(layout, id: \.digit) { item in
                                let c = centerFor(col: item.col, row: item.row)
                                Circle()
                                    .fill(Color.white.opacity(0.10))
                                    .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 1))
                                    .frame(width: realBtnD * previewScale, height: realBtnD * previewScale)
                                    .position(c)
                            }
                        }

                        // Draw each digit PNG at its real scaled size centered on its button
                        ForEach(layout, id: \.digit) { item in
                            if let img = decodedImages[item.digit], let cg = img.cgImage {
                                let c = centerFor(col: item.col, row: item.row)
                                let btnPt = realBtnD * previewScale
                                if circularCrop {
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFill()
                                        .scaleEffect(x: scaleX, y: scaleY)
                                        .frame(width: btnPt, height: btnPt)
                                        .clipShape(Circle())
                                        .position(c)
                                } else {
                                    let wPt = (CGFloat(cg.width) / screenScale) * scaleX * previewScale
                                    let hPt = (CGFloat(cg.height) / screenScale) * scaleY * previewScale
                                    Image(uiImage: img)
                                        .resizable()
                                        .frame(width: wPt, height: hPt)
                                        .position(c)
                                }
                            }
                        }
                    }
                    .frame(width: canvasW, height: canvasH)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

                    // Quick preset buttons
                    HStack(spacing: 8) {
                        let presets: [CGFloat] = [1.0, 1.08, 1.14, 1.20]
                        ForEach(presets, id: \.self) { preset in
                            Button("\(Int(round(preset * 100)))%") {
                                scaleX = preset
                                scaleY = preset
                            }
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundColor(abs(scaleX - preset) < 0.01 && abs(scaleY - preset) < 0.01 ? .black : Theme.text)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(abs(scaleX - preset) < 0.01 && abs(scaleY - preset) < 0.01 ? accent : Theme.cardHi)
                            )
                        }
                        Spacer()
                        Button("Сброс") {
                            scaleX = 1.0
                            scaleY = 1.0
                            circularCrop = false
                        }
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundColor(accent)
                    }

                    // Scale controls
                    VStack(spacing: 10) {
                        Toggle("Связать ширину и высоту", isOn: $lockAspect)
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundColor(Theme.text)
                            .tint(accent)

                        VStack(spacing: 2) {
                            HStack {
                                Text(lockAspect ? "Масштаб: \(Int(round(scaleX * 100)))%" : "Ширина (X): \(Int(round(scaleX * 100)))%")
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                    .foregroundColor(Theme.dim)
                                Spacer()
                            }
                            Slider(value: Binding(
                                get: { scaleX },
                                set: { v in
                                    scaleX = v
                                    if lockAspect { scaleY = v }
                                }
                            ), in: 0.60...1.60)
                            .tint(accent)
                        }

                        if !lockAspect {
                            VStack(spacing: 2) {
                                HStack {
                                    Text("Высота (Y): \(Int(round(scaleY * 100)))%")
                                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                        .foregroundColor(Theme.dim)
                                    Spacer()
                                }
                                Slider(value: $scaleY, in: 0.60...1.60)
                                    .tint(accent)
                            }
                        }

                        Toggle("Обрезать по кругу", isOn: $circularCrop)
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundColor(Theme.text)
                            .tint(accent)

                        Toggle("Показать контуры кружков", isOn: $showCircleGuides)
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundColor(Theme.text)
                            .tint(accent)
                    }
                    .voidCard(pad: 14)

                    PrimaryButton(title: "Применить на пинкод", color: accent) {
                        let out = PasscodeThemeInstaller.transformDigitImages(
                            rawDigits,
                            scaleX: scaleX,
                            scaleY: scaleY,
                            circularCrop: circularCrop
                        )
                        onApply(out)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .onAppear {
            var map: [Int: UIImage] = [:]
            for (d, data) in rawDigits {
                if let img = UIImage(data: data) {
                    map[d] = img
                }
            }
            decodedImages = map
        }
    }
}

// MARK: - Native UIKit DocumentPicker (always allows .tendies / .passthm / any file)

struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                DispatchQueue.main.async { self.onPick(url) }
            }
        }
    }
}

private func asDict(_ v: Any?) -> [AnyHashable: Any] { v as? [AnyHashable: Any] ?? [:] }

private extension Dictionary where Key == AnyHashable {
    func str(_ k: String) -> String { self[k] as? String ?? "" }
    func bool(_ k: String) -> Bool { self[k] as? Bool ?? false }
}
