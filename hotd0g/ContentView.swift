import SwiftUI
import PhotosUI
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
    @State private var connected = false
    @State private var cards: [WalletCard] = []
    @State private var selectedCardID: String = ""
    @State private var currentCardPreview: UIImage?

    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var croppedPreview: UIImage?

    private var selectedCard: WalletCard? {
        cards.first(where: { $0.id == selectedCardID })
    }

    private var backgroundAssets: [WalletAsset] {
        guard let card = selectedCard else { return [] }
        let bgs = card.assets.filter { isBackgroundLayer($0.name) }
        return bgs.isEmpty ? Array(card.assets.prefix(1)) : bgs
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("1. Сканирование карт") {
                    Button("1. Сканировать карты Wallet + TelephonyUI") {
                        scanAll()
                    }
                    if !cards.isEmpty {
                        Text("Найдено карт (.pkpass): \(cards.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !cards.isEmpty {
                    Section("2. Выбор карты") {
                        Picker("Карта", selection: $selectedCardID) {
                            ForEach(cards) { card in
                                Text("\(card.title) (\(card.assets.count) PNG)").tag(card.id)
                            }
                        }
                        if let card = selectedCard {
                            if !card.subtitle.isEmpty {
                                Text(card.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if let cur = currentCardPreview {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Текущая обложка:")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Image(uiImage: cur)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxHeight: 140)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                            }
                            Text("Слоёв обложки для замены: \(backgroundAssets.map { "\($0.name) [\($0.width)x\($0.height)]" }.joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("3. Новое фото и применение") {
                        PhotosPicker(selection: $pickedItem, matching: .images) {
                            Label(pickedImage == nil ? "Выбрать фото из галереи" : "Выбрать другое фото", systemImage: "photo")
                        }
                        if let preview = croppedPreview {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Превью после обрезки:")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Image(uiImage: preview)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxHeight: 140)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        Button("2. Заменить все слои обложки + очистить .cache") {
                            applyImageToSelectedCard()
                        }
                        .disabled(pickedImage == nil || backgroundAssets.isEmpty)

                        Button("Откатить оригинал из бэкапа + очистить .cache", role: .destructive) {
                            restoreSelectedCard()
                        }
                        .disabled(backgroundAssets.isEmpty)
                    }
                }

                Section("Лог (Documents/hotd0g_wallet.log)") {
                    ScrollViewReader { proxy in
                        ScrollView {
                            Text(console.output)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("bottom")
                        }
                        .frame(height: 220)
                        .onChange(of: console.output) { _, _ in
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                    }
                    HStack {
                        Button("Копировать лог") {
                            UIPasteboard.general.string = console.output
                        }
                        Spacer()
                        Button("Очистить") {
                            console.clear()
                        }
                    }
                }
            }
            .navigationTitle("Wallet Card Lab v2")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { console.start() }
            .onChange(of: selectedCardID) { _, _ in
                loadCurrentCardPreview()
                recomputePreviewCrop()
            }
            .onChange(of: pickedItem) { _, newItem in
                loadPickedPhoto(newItem)
            }
        }
    }

    // MARK: - Actions

    private func ensureConnected() {
        if !connected {
            let r = asDict(hd_connect())
            connected = r.bool("ok")
            console.append("connect: ok=\(connected)")
        }
    }

    private func scanAll() {
        ensureConnected()
        cards = []

        // Check TelephonyUI cache paths for passcode customization
        for telPath in [
            "/private/var/mobile/Library/Caches/TelephonyUI-9",
            "/private/var/mobile/Library/Caches/TelephonyUI-10",
            "/private/var/mobile/Library/Caches/TelephonyUI-8"
        ] {
            let g = asDict(hd_fid_grant(telPath))
            console.append("[TelephonyUI] \(telPath) -> ok=\(g.bool("ok")) token=\(g["tokenClass"] ?? "none")")
            if g.bool("ok"), !g.str("resolved").isEmpty {
                let entries = asDict(hd_list(g.str("resolved")))["entries"] as? [[AnyHashable: Any]] ?? []
                console.append("[TelephonyUI] \(telPath) entries=\(entries.count): \(entries.prefix(6).map { $0.str("name") }.joined(separator: ", "))")
            }
        }

        // Scan Wallet Cards (.pkpass only; map sibling .cache folder)
        let cardsPath = "/private/var/mobile/Library/Passes/Cards"
        let grant = asDict(hd_fid_grant(cardsPath))
        let ok = grant.bool("ok")
        let resolved = grant.str("resolved")
        console.append("[Wallet] fid_grant ok=\(ok) resolved=\(resolved) token=\(grant["tokenClass"] ?? "none")")
        guard ok, !resolved.isEmpty else {
            console.append("[Wallet] FAILED: \(grant["error"] ?? grant["detail"] ?? "?")")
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
            var subtitle = name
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

            // Log sibling .cache contents
            let cacheEntries = asDict(hd_list(cachePath))["entries"] as? [[AnyHashable: Any]] ?? []
            console.append("[Card] \(title) | PNGs=\(assets.count) | .cache items=\(cacheEntries.count)")
            found.append(WalletCard(id: name, folderName: name, folderPath: cardPath, cachePath: cachePath, title: title, subtitle: subtitle, assets: assets))
        }

        cards = found
        if let first = found.first {
            selectedCardID = first.id
            loadCurrentCardPreview()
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
                    console.append("Picked photo: \(Int(img.size.width))x\(Int(img.size.height))")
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
        console.append("[Cache] Clearing \(entries.count) items in \(card.cachePath)")
        var removed = 0
        for e in entries {
            let name = e.str("name")
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            let target = card.cachePath + "/" + name
            let rm = asDict(hd_remove(target))
            if rm.bool("ok") {
                removed += 1
            } else {
                console.append("[Cache] Failed removing \(name): \(rm["error"] ?? "?")")
            }
        }
        console.append("[Cache] Removed \(removed)/\(entries.count) cached items")
    }

    private func applyImageToSelectedCard() {
        guard let card = selectedCard, let img = pickedImage else { return }
        for asset in backgroundAssets {
            let bURL = backupURL(card: card, asset: asset)
            if !FileManager.default.fileExists(atPath: bURL.path) {
                let rd = asDict(hd_read(asset.fullPath, 0, 15_000_000))
                if rd.bool("ok"), let orig = rd["data"] as? Data {
                    try? orig.write(to: bURL)
                    console.append("[Backup] Saved \(asset.name) (\(orig.count) B)")
                }
            }
            guard let outImg = renderCropped(img: img, width: asset.width, height: asset.height),
                  let png = outImg.pngData() else {
                console.append("[Write] Skip \(asset.name) (render failed)")
                continue
            }
            let wr = asDict(hd_write(asset.fullPath, png))
            if wr.bool("ok") {
                console.append("[Write] OK \(asset.name) [\(asset.width)x\(asset.height)] (\(wr["bytesWritten"] ?? 0) B)")
            } else {
                console.append("[Write] FAIL \(asset.name): errno=\(wr["errnoValue"] ?? "?") err=\(wr["error"] ?? "?")")
            }
        }
        clearCacheFolder(for: card)
        loadCurrentCardPreview()
        console.append("DONE! Reboot iPhone to let passd rebuild Wallet cache.")
    }

    private func restoreSelectedCard() {
        guard let card = selectedCard else { return }
        for asset in backgroundAssets {
            let bURL = backupURL(card: card, asset: asset)
            guard let orig = try? Data(contentsOf: bURL) else {
                console.append("[Restore] No backup for \(asset.name)")
                continue
            }
            let wr = asDict(hd_write(asset.fullPath, orig))
            console.append("[Restore] \(asset.name): ok=\(wr.bool("ok"))")
        }
        clearCacheFolder(for: card)
        loadCurrentCardPreview()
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

private func asDict(_ v: Any?) -> [AnyHashable: Any] { v as? [AnyHashable: Any] ?? [:] }

private extension Dictionary where Key == AnyHashable {
    func str(_ k: String) -> String { self[k] as? String ?? "" }
    func bool(_ k: String) -> Bool { self[k] as? Bool ?? false }
}
