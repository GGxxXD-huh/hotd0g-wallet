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
    @State private var selectedAssetID: String = ""

    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var croppedPreview: UIImage?
    @State private var croppedPNGData: Data?

    private var selectedCard: WalletCard? {
        cards.first(where: { $0.id == selectedCardID })
    }

    private var selectedAsset: WalletAsset? {
        selectedCard?.assets.first(where: { $0.id == selectedAssetID })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("1. Эксплоит и индексация") {
                    Button("1. Проверить доступ (Wallet + Passcode)") {
                        scanAll()
                    }
                    if !cards.isEmpty {
                        Text("Найдено карт: \(cards.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !cards.isEmpty {
                    Section("2. Выбор карты и слоя") {
                        Picker("Карта", selection: $selectedCardID) {
                            ForEach(cards) { card in
                                Text("\(card.title) (\(card.assets.count) PNG)").tag(card.id)
                            }
                        }
                        if let card = selectedCard {
                            if !card.subtitle.isEmpty {
                                Text(card.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if card.assets.isEmpty {
                                Text("PNG-файлы в этой карте не найдены")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            } else {
                                Picker("Файл обложки", selection: $selectedAssetID) {
                                    ForEach(card.assets) { asset in
                                        Text("\(asset.name) [\(asset.width)x\(asset.height)] \(asset.writable ? "RW" : "RO")")
                                            .tag(asset.id)
                                    }
                                }
                            }
                        }
                    }

                    Section("3. Фото и обрезка") {
                        PhotosPicker(selection: $pickedItem, matching: .images) {
                            Label(pickedImage == nil ? "Выбрать фото из галереи" : "Выбрать другое фото", systemImage: "photo")
                        }
                        if let asset = selectedAsset {
                            Text("Целевой размер: \(asset.width) x \(asset.height) px")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let preview = croppedPreview {
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 160)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        Button("2. Применить фото на карту") {
                            applyImageToSelectedAsset()
                        }
                        .disabled(croppedPNGData == nil || selectedAsset == nil)

                        Button("Откатить оригинал из бэкапа", role: .destructive) {
                            restoreSelectedAsset()
                        }
                        .disabled(selectedAsset == nil)
                    }
                }

                Section("Лог (пишется в Documents/hotd0g_wallet.log)") {
                    ScrollViewReader { proxy in
                        ScrollView {
                            Text(console.output)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("bottom")
                        }
                        .frame(height: 240)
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
            .navigationTitle("hotd0g Wallet Lab")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { console.start() }
            .onChange(of: selectedCardID) { _, _ in
                pickDefaultAsset()
                recomputeCrop()
            }
            .onChange(of: selectedAssetID) { _, _ in
                recomputeCrop()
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
            console.append("connect: ok=\(connected) control=\(r["control"] ?? "?")")
        }
    }

    private func scanAll() {
        ensureConnected()
        cards = []

        // 1. Check TelephonyUI caches (passcode buttons)
        let cachesPath = "/private/var/mobile/Library/Caches"
        let cachesGrant = asDict(hd_fid_grant(cachesPath))
        let cachesOK = cachesGrant.bool("ok")
        let cachesResolved = cachesGrant.str("resolved")
        console.append("[Caches] ok=\(cachesOK) token=\(cachesGrant["tokenClass"] ?? "?") err=\(cachesGrant["error"] ?? "none")")
        if cachesOK, !cachesResolved.isEmpty {
            let entries = asDict(hd_list(cachesResolved))["entries"] as? [[AnyHashable: Any]] ?? []
            let tel = entries.map { $0.str("name") }.filter { $0.lowercased().contains("telephony") }
            console.append("[Caches] total=\(entries.count), TelephonyUI entries: \(tel.isEmpty ? "NONE" : tel.joined(separator: ", "))")
        }

        // 2. Grant & index Wallet Passes/Cards
        let cardsPath = "/private/var/mobile/Library/Passes/Cards"
        let grant = asDict(hd_fid_grant(cardsPath))
        let ok = grant.bool("ok")
        let resolved = grant.str("resolved")
        let tokenClass = grant["tokenClass"] as? String ?? "none"
        console.append("[Wallet] fid_grant ok=\(ok) resolved=\(resolved) token=\(tokenClass)")
        guard ok, !resolved.isEmpty else {
            console.append("[Wallet] FAILED: \(grant["error"] ?? grant["detail"] ?? "?")")
            return
        }

        let writableRoot = asDict(hd_status(resolved)).bool("writable")
        console.append("[Wallet] Cards root W_OK=\(writableRoot)")

        let entries = asDict(hd_list(resolved))["entries"] as? [[AnyHashable: Any]] ?? []
        console.append("[Wallet] Listed \(entries.count) items in Cards")

        var found: [WalletCard] = []
        for e in entries where e.bool("isDir") {
            let name = e.str("name")
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            let cardPath = resolved + "/" + name
            // Ensure grant on subfolder too if needed
            let cardEntries = asDict(hd_list(cardPath))["entries"] as? [[AnyHashable: Any]] ?? []

            var title = name
            var subtitle = ""
            if cardEntries.contains(where: { $0.str("name") == "pass.json" }) {
                let rd = asDict(hd_read(cardPath + "/pass.json", 0, 65536))
                if rd.bool("ok"), let data = rd["data"] as? Data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let desc = obj["description"] as? String ?? ""
                    let org = obj["organizationName"] as? String ?? ""
                    let logo = obj["logoText"] as? String ?? ""
                    let ptid = obj["passTypeIdentifier"] as? String ?? ""
                    let parts = [org, desc, logo].filter { !$0.isEmpty }
                    if !parts.isEmpty {
                        title = parts.joined(separator: " — ")
                    }
                    subtitle = ptid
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
                let isWritable = st.bool("writable")
                let sz = st["size"] as? Int ?? 0
                assets.append(WalletAsset(id: fpath, name: fname, fullPath: fpath, width: w, height: h, sizeBytes: sz, writable: isWritable))
            }

            assets.sort { a, b in
                let pa = priorityScore(a.name)
                let pb = priorityScore(b.name)
                if pa != pb { return pa > pb }
                return (a.width * a.height) > (b.width * b.height)
            }

            console.append("[Card] \(title) (\(name)) -> \(assets.count) PNGs")
            for a in assets {
                console.append("   • \(a.name) [\(a.width)x\(a.height)] W_OK=\(a.writable)")
            }
            found.append(WalletCard(id: name, folderName: name, folderPath: cardPath, title: title, subtitle: subtitle, assets: assets))
        }

        cards = found
        if let first = found.first {
            selectedCardID = first.id
            pickDefaultAsset()
        }
    }

    private func priorityScore(_ name: String) -> Int {
        let lower = name.lowercased()
        if lower.contains("cardbackgroundcombined") { return 100 }
        if lower.contains("cardbackground") { return 90 }
        if lower.contains("background") { return 80 }
        if lower.contains("strip") { return 70 }
        if lower.contains("thumbnail") { return 60 }
        return 10
    }

    private func pickDefaultAsset() {
        selectedAssetID = selectedCard?.assets.first?.id ?? ""
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = UIImage(data: data) {
                await MainActor.run {
                    pickedImage = img
                    console.append("Picked photo: \(Int(img.size.width))x\(Int(img.size.height))")
                    recomputeCrop()
                }
            }
        }
    }

    private func recomputeCrop() {
        guard let img = pickedImage, let asset = selectedAsset, asset.width > 0, asset.height > 0 else {
            croppedPreview = pickedImage
            croppedPNGData = nil
            return
        }
        let targetSize = CGSize(width: asset.width, height: asset.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let outImg = renderer.image { _ in
            let scale = max(targetSize.width / img.size.width, targetSize.height / img.size.height)
            let w = img.size.width * scale
            let h = img.size.height * scale
            let x = (targetSize.width - w) / 2.0
            let y = (targetSize.height - h) / 2.0
            img.draw(in: CGRect(x: x, y: y, width: w, height: h))
        }
        croppedPreview = outImg
        croppedPNGData = outImg.pngData()
        console.append("Cropped to \(asset.width)x\(asset.height) PNG (\(croppedPNGData?.count ?? 0) bytes)")
    }

    private func backupURL(card: WalletCard, asset: WalletAsset) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(card.folderName)__\(asset.name)")
    }

    private func applyImageToSelectedAsset() {
        guard let card = selectedCard, let asset = selectedAsset, let data = croppedPNGData else { return }
        let bURL = backupURL(card: card, asset: asset)
        if !FileManager.default.fileExists(atPath: bURL.path) {
            let rd = asDict(hd_read(asset.fullPath, 0, 10_000_000))
            if rd.bool("ok"), let orig = rd["data"] as? Data {
                try? orig.write(to: bURL)
                console.append("[Backup] Saved original (\(orig.count) B) -> \(bURL.lastPathComponent)")
            } else {
                console.append("[Backup] Warning: could not read original before write")
            }
        }
        let wr = asDict(hd_write(asset.fullPath, data))
        if wr.bool("ok") {
            console.append("[Write] SUCCESS wrote \(wr["bytesWritten"] ?? 0) B to \(asset.fullPath). Reboot/kill passd to see in Wallet.")
        } else {
            console.append("[Write] FAILED errno=\(wr["errnoValue"] ?? "?") err=\(wr["error"] ?? "?")")
        }
    }

    private func restoreSelectedAsset() {
        guard let card = selectedCard, let asset = selectedAsset else { return }
        let bURL = backupURL(card: card, asset: asset)
        guard let orig = try? Data(contentsOf: bURL) else {
            console.append("[Restore] No backup found at \(bURL.lastPathComponent)")
            return
        }
        let wr = asDict(hd_write(asset.fullPath, orig))
        if wr.bool("ok") {
            console.append("[Restore] SUCCESS restored \(orig.count) B to \(asset.fullPath)")
        } else {
            console.append("[Restore] FAILED errno=\(wr["errnoValue"] ?? "?") err=\(wr["error"] ?? "?")")
        }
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
