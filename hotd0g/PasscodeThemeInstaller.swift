import Foundation
import UIKit

struct PasscodeScanResult {
    let dirPath: String
    let files: [String]
}

enum PasscodeThemeInstaller {
    static let digitSuffixes: [Int: String] = [
        0: "0---",
        1: "1---",
        2: "2-A B C--",
        3: "3-D E F--",
        4: "4-G H I--",
        5: "5-J K L--",
        6: "6-M N O--",
        7: "7-P Q R S--",
        8: "8-T U V--",
        9: "9-W X Y Z--"
    ]

    static func defaultButtonPixelSize() -> Int {
        let w = UIScreen.main.bounds.width
        let scale = UIScreen.main.scale
        // Standard iOS TelephonyUI keypad button diameter in points:
        // 75pt on 375pt devices (225px @3x), 78pt on 390-402pt (234px @3x), 84pt on 428-440pt Pro Max (252px @3x)
        let pt: CGFloat
        if w >= 428 { pt = 84 }
        else if w >= 390 { pt = 78 }
        else { pt = 75 }
        return Int(round(pt * scale))
    }

    private static func parsePNGSize(_ data: Data) -> (Int, Int) {
        let bytes = [UInt8](data)
        guard bytes.count >= 24,
              bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 else {
            return (0, 0)
        }
        let w = (Int(bytes[16]) << 24) | (Int(bytes[17]) << 16) | (Int(bytes[18]) << 8) | Int(bytes[19])
        let h = (Int(bytes[20]) << 24) | (Int(bytes[21]) << 16) | (Int(bytes[22]) << 8) | Int(bytes[23])
        return (w, h)
    }

    private static func detectButtonSize(in dirs: [String], log: (String) -> Void) -> Int {
        for dir in dirs {
            let entries = (hd_list(dir) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
            for e in entries where !isDirEntry(e) {
                let name = e["name"] as? String ?? ""
                guard name.lowercased().hasSuffix(".png") else { continue }
                let rd = hd_read(dir + "/" + name, 0, 32) as? [AnyHashable: Any] ?? [:]
                if let hdr = rd["data"] as? Data {
                    let (w, h) = parsePNGSize(hdr)
                    if w >= 150 && w <= 400 && w == h {
                        log("[Passcode] Detected native button size \(w)x\(h) from \(name)")
                        return w
                    }
                }
            }
        }
        let def = defaultButtonPixelSize()
        log("[Passcode] Using screen-matched button size \(def)x\(def)")
        return def
    }

    static func grantSystemTelephonyUI(log: (String) -> Void) -> String? {
        let attempts = [
            ("/private/var/mobile/Library/Caches/TelephonyUI-10", ""),
            ("/private/var/mobile/Library/Caches", "/TelephonyUI-10"),
            ("/private/var/mobile/Library", "/Caches/TelephonyUI-10")
        ]
        for (grantPath, suffix) in attempts {
            let g = hd_fid_grant(grantPath) as? [AnyHashable: Any] ?? [:]
            let ok = g["ok"] as? Bool ?? false
            let resolved = g["resolved"] as? String ?? ""
            log("[Passcode] fid_grant \(grantPath) -> ok=\(ok) token=\(g["tokenClass"] ?? "none")")
            if ok, !resolved.isEmpty {
                let target = resolved + suffix
                _ = hd_mkdir(target)
                let st = hd_status(target) as? [AnyHashable: Any] ?? [:]
                log("[Passcode] system target \(target) exists=\(st["exists"] ?? false) W_OK=\(st["writable"] ?? false)")
                if st["writable"] as? Bool ?? false {
                    return target
                }
            }
        }
        return nil
    }

    static func collectTargetDirs(log: (String) -> Void) -> [String] {
        var targetDirs: [String] = []
        if let sysDir = grantSystemTelephonyUI(log: log) {
            targetDirs.append(sysDir)
        }
        let telHits = hd_search_inodes("TelephonyUI") ?? []
        var seen = Set<String>(targetDirs)
        for h in telHits {
            let norm = h.hasPrefix("/private") ? h : "/private" + h
            let dir = norm.lowercased().hasSuffix(".png") ? (norm as NSString).deletingLastPathComponent : norm
            if dir.hasPrefix("/private/var/mobile/Containers") && seen.insert(dir).inserted {
                let g = hd_photos_grant(dir) as? [AnyHashable: Any] ?? [:]
                if g["ok"] as? Bool ?? false, let url = g["url"] as? String, !url.isEmpty {
                    targetDirs.append(url)
                }
            }
        }
        return targetDirs
    }

    static func scanTelephonyUI(log: (String) -> Void) -> PasscodeScanResult? {
        let allDirs = collectTargetDirs(log: log)
        guard let primary = allDirs.first else {
            log("[Passcode] No writable TelephonyUI-10 directory found")
            return nil
        }
        let entries = (hd_list(primary) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
        let files = entries.filter { !isDirEntry($0) }.compactMap { $0["name"] as? String }.sorted()
        log("[Passcode] Primary dir: \(primary) (\(files.count) existing files)")
        return PasscodeScanResult(dirPath: primary, files: files)
    }

    private static func backupDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("passcode_backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func digitForFilename(_ name: String) -> Int? {
        let base = (name as NSString).lastPathComponent.lowercased()
        if let first = base.first, let d = Int(String(first)), d >= 0 && d <= 9 {
            return d
        }
        for p in base.split(separator: "-") {
            if p.count == 1, let d = Int(p), d >= 0 && d <= 9 {
                return d
            }
        }
        return nil
    }

    private static func renderCircularButtonPNG(_ data: Data, size: Int) -> Data? {
        guard let img = UIImage(data: data), size > 0 else { return nil }
        let targetSize = CGSize(width: size, height: size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let out = renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: targetSize)
            UIBezierPath(ovalIn: rect).addClip()
            let scale = max(targetSize.width / img.size.width, targetSize.height / img.size.height)
            let w = img.size.width * scale
            let h = img.size.height * scale
            let x = (targetSize.width - w) / 2.0
            let y = (targetSize.height - h) / 2.0
            img.draw(in: CGRect(x: x, y: y, width: w, height: h))
        }
        return out.pngData()
    }

    static func installDigitImages(_ pngMap: [Int: Data], preserveOriginalSize: Bool = true, log: (String) -> Void) -> (ok: Bool, replaced: Int, message: String) {
        let targetDirs = collectTargetDirs(log: log)
        guard !targetDirs.isEmpty else {
            return (false, 0, "Не удалось открыть папку TelephonyUI-10 (см. лог)")
        }

        let btnSize = detectButtonSize(in: targetDirs, log: log)
        let bDir = backupDir()
        var totalWritten = 0
        let locales = ["ru", "en", "be", "other"]
        let variants = ["white.png", "white-bold.png"]

        for dir in targetDirs {
            log("[Passcode] Writing to \(dir) (preserveOriginal=\(preserveOriginalSize)) ...")
            let existing = (hd_list(dir) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
            for e in existing where !isDirEntry(e) {
                let name = e["name"] as? String ?? ""
                guard name.lowercased().hasSuffix(".png") else { continue }
                let bURL = bDir.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: bURL.path) {
                    let rd = hd_read(dir + "/" + name, 0, 5_000_000) as? [AnyHashable: Any] ?? [:]
                    if let orig = rd["data"] as? Data { try? orig.write(to: bURL) }
                }
            }

            for (digit, rawImg) in pngMap {
                guard let suffix = digitSuffixes[digit] else { continue }
                let outData: Data?
                if preserveOriginalSize {
                    // Keep original PNG bytes intact (oversized / seamless .passthm stays seamless!)
                    let isPNG = rawImg.count >= 8 && rawImg[0] == 0x89 && rawImg[1] == 0x50 && rawImg[2] == 0x4E && rawImg[3] == 0x47
                    outData = isPNG ? rawImg : UIImage(data: rawImg)?.pngData()
                } else {
                    outData = renderCircularButtonPNG(rawImg, size: btnSize)
                }
                guard let finalPNG = outData else { continue }
                for loc in locales {
                    for v in variants {
                        let fname = "\(loc)-\(suffix)\(v)"
                        let wr = hd_write(dir + "/" + fname, finalPNG) as? [AnyHashable: Any] ?? [:]
                        if wr["ok"] as? Bool ?? false {
                            totalWritten += 1
                        }
                    }
                }
            }
        }

        log("[Passcode] Total PNG files written: \(totalWritten)")
        return (totalWritten > 0, totalWritten, totalWritten > 0
            ? "Записано \(totalWritten) файлов в TelephonyUI-10! Перезагрузи iPhone."
            : "Не удалось записать файлы (см. лог)")
    }

    static func parsePassthm(fileURL: URL) -> Result<[Int: Data], Error> {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }

        guard let zipData = try? Data(contentsOf: fileURL) else {
            return .failure(NSError(domain: "PasscodeTheme", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось прочитать \(fileURL.lastPathComponent)"]))
        }
        do {
            let entries = try SimpleZip.extractEntries(from: zipData)
            var pngMap: [Int: Data] = [:]
            for e in entries where !e.isDirectory {
                let lower = e.path.lowercased()
                guard lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg"),
                      let d = digitForFilename(e.path),
                      pngMap[d] == nil else { continue }
                pngMap[d] = e.data
            }
            if pngMap.isEmpty {
                return .failure(NSError(domain: "PasscodeTheme", code: 2, userInfo: [NSLocalizedDescriptionKey: "В .passthm не найдено картинок цифр (0..9)"]))
            }
            return .success(pngMap)
        } catch {
            return .failure(error)
        }
    }

    static func transformDigitImages(
        _ pngMap: [Int: Data],
        scaleX: CGFloat,
        scaleY: CGFloat,
        circularCrop: Bool
    ) -> [Int: Data] {
        let isIdentity = abs(scaleX - 1.0) < 0.005 && abs(scaleY - 1.0) < 0.005 && !circularCrop
        if isIdentity { return pngMap }

        let btnPx = CGFloat(defaultButtonPixelSize())
        var out: [Int: Data] = [:]
        for (digit, raw) in pngMap {
            guard let img = UIImage(data: raw), let cg = img.cgImage else {
                out[digit] = raw
                continue
            }
            let srcW = CGFloat(cg.width)
            let srcH = CGFloat(cg.height)
            guard srcW > 0, srcH > 0 else {
                out[digit] = raw
                continue
            }
            let targetW = max(16, min(2048, round(srcW * scaleX)))
            let targetH = max(16, min(2048, round(srcH * scaleY)))
            let outSize = circularCrop ? CGSize(width: btnPx, height: btnPx) : CGSize(width: targetW, height: targetH)

            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1.0
            fmt.opaque = false
            let renderer = UIGraphicsImageRenderer(size: outSize, format: fmt)
            let rendered = renderer.image { _ in
                if circularCrop {
                    let rect = CGRect(origin: .zero, size: outSize)
                    UIBezierPath(ovalIn: rect).addClip()
                    let fit = max(outSize.width / srcW, outSize.height / srcH)
                    let drawW = srcW * fit * scaleX
                    let drawH = srcH * fit * scaleY
                    let drawX = (outSize.width - drawW) / 2.0
                    let drawY = (outSize.height - drawH) / 2.0
                    img.draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
                } else {
                    img.draw(in: CGRect(origin: .zero, size: outSize))
                }
            }
            if let png = rendered.pngData() {
                out[digit] = png
            }
        }
        return out
    }

    static func installPassthm(fileURL: URL, log: (String) -> Void) -> (ok: Bool, replaced: Int, message: String) {
        switch parsePassthm(fileURL: fileURL) {
        case .failure(let err):
            return (false, 0, err.localizedDescription)
        case .success(let pngMap):
            log("[Passcode] Parsed digits from .passthm: \(pngMap.keys.sorted())")
            return installDigitImages(pngMap, preserveOriginalSize: true, log: log)
        }
    }

    private static func isDirEntry(_ e: [AnyHashable: Any]) -> Bool {
        e["isDir"] as? Bool ?? false
    }

    static func restorePasscode(log: (String) -> Void) -> String {
        var removed = 0
        for dir in collectTargetDirs(log: log) {
            let entries = (hd_list(dir) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
            for e in entries where !isDirEntry(e) {
                let name = e["name"] as? String ?? ""
                if (hd_remove(dir + "/" + name) as? [AnyHashable: Any])?["ok"] as? Bool ?? false {
                    removed += 1
                }
            }
        }
        log("[Passcode] Cleared \(removed) cached files from TelephonyUI-10")
        return "Очищено \(removed) файлов кэша пинкода! Перезагрузи iPhone — вернутся стандартные кнопки."
    }
}
