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

    // Passcode (.passthm) state
    @State private var showPassthmImporter = false
    @State private var pickedPassthmURL: URL?
    @State private var passcodeStatus: String = ""
    @State private var passcodeDirInfo: String = ""
    @State private var passcodeBusy = false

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
                                applyAppleCashShimmerToSelectedCard()
                            } label: {
                                HStack {
                                    Image(systemName: "sparkles")
                                    Text("Добавить перелив Apple Cash (PBR)")
                                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.cardHi))
                                .foregroundColor(accentColor)
                            }
                            .buttonStyle(PressScale())
                            .disabled(selectedCard == nil)

                            HStack(spacing: 16) {
                                Button {
                                    removeShimmerFromSelectedCard()
                                } label: {
                                    Text("Убрать перелив")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .foregroundColor(Theme.dim)
                                        .padding(.vertical, 6)
                                }
                                .buttonStyle(PressScale())

                                Button {
                                    restoreSelectedCard()
                                } label: {
                                    Text("Откатить оригинал")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .foregroundColor(Theme.bad)
                                        .padding(.vertical, 6)
                                }
                                .buttonStyle(PressScale())
                            }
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
                passcodeStatus = "Выбран файл: \(url.lastPathComponent)"
                console.append("[Passcode] Selected \(url.lastPathComponent) -> \(url.path)")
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

    private func applyAppleCashShimmerToSelectedCard() {
        guard let targetCard = selectedCard else { return }
        // Find Apple Cash (or any card that already has metalness@3x.png and normal@3x.png)
        guard let sourceCard = cards.first(where: { card in
            card.assets.contains(where: { $0.name == "metalness@3x.png" }) &&
            card.assets.contains(where: { $0.name == "normal@3x.png" })
        }) else {
            walletBanner = "Карта Apple Cash с metalness/normal не найдена"
            console.append("[PBR] No source card with metalness@3x.png + normal@3x.png found")
            return
        }
        guard sourceCard.id != targetCard.id else {
            walletBanner = "Выбери другую карту (сейчас выбрана сама Apple Cash)"
            return
        }

        // Determine target pixel size from selected card's primary background/diffuse layer
        let refAsset = backgroundAssets.first
        let targetW = (refAsset?.width ?? 0) > 0 ? refAsset!.width : 1536
        let targetH = (refAsset?.height ?? 0) > 0 ? refAsset!.height : 969

        let pbrFiles = ["metalness@3x.png", "metalnessArmed@3x.png", "normal@3x.png", "normalArmed@3x.png"]
        var written = 0
        for fname in pbrFiles {
            guard let srcAsset = sourceCard.assets.first(where: { $0.name == fname }) else { continue }
            let rd = asDict(hd_read(srcAsset.fullPath, 0, 15_000_000))
            guard rd.bool("ok"), let rawData = rd["data"] as? Data, let srcImg = UIImage(data: rawData),
                  let resized = renderCropped(img: srcImg, width: targetW, height: targetH),
                  let png = resized.pngData() else {
                console.append("[PBR] Failed to read/resize \(fname)")
                continue
            }
            let destPath = targetCard.folderPath + "/" + fname
            let wr = asDict(hd_write(destPath, png))
            if wr.bool("ok") {
                written += 1
                console.append("[PBR] Wrote \(fname) [\(targetW)x\(targetH)] -> \(targetCard.title)")
            } else {
                console.append("[PBR] Write failed \(fname): \(wr["error"] ?? "?")")
            }
        }

        // If target card has no diffuse@3x.png yet, mirror its current cover into diffuse@3x.png
        if !targetCard.assets.contains(where: { $0.name == "diffuse@3x.png" }), let ref = refAsset {
            let rd = asDict(hd_read(ref.fullPath, 0, 15_000_000))
            if rd.bool("ok"), let coverData = rd["data"] as? Data {
                let wr = asDict(hd_write(targetCard.folderPath + "/diffuse@3x.png", coverData))
                console.append("[PBR] Created diffuse@3x.png from \(ref.name): ok=\(wr.bool("ok"))")
            }
        }

        clearCacheFolder(for: targetCard)
        walletBanner = "Перелив добавлен (\(written) PBR-слоёв). Перезагрузи iPhone!"
        console.append("[PBR] Done applying Apple Cash shimmer to \(targetCard.title)")
    }

    private func removeShimmerFromSelectedCard() {
        guard let targetCard = selectedCard else { return }
        let pbrFiles = ["metalness@3x.png", "metalnessArmed@3x.png", "normal@3x.png", "normalArmed@3x.png"]
        var removed = 0
        for fname in pbrFiles {
            if asDict(hd_remove(targetCard.folderPath + "/" + fname)).bool("ok") {
                removed += 1
            }
        }
        clearCacheFolder(for: targetCard)
        walletBanner = "Удалено PBR-слоёв: \(removed). Перезагрузи iPhone!"
        console.append("[PBR] Removed \(removed) shimmer layers from \(targetCard.title)")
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
