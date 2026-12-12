import Foundation
import UIKit

struct PasscodeScanResult {
    let dirPath: String
    let files: [String]
}

enum PasscodeThemeInstaller {
    static func scanTelephonyUI(log: (String) -> Void) -> PasscodeScanResult? {
        // First search the full 68k inode map for any TelephonyUI or cpbitmap paths!
        let telHits = hd_search_inodes("TelephonyUI") ?? []
        log("[Passcode] inode search 'TelephonyUI': \(telHits.count) hits")
        for h in telHits.prefix(15) { log("   hit: \(h)") }

        let cpHits = hd_search_inodes("cpbitmap") ?? []
        log("[Passcode] inode search 'cpbitmap': \(cpHits.count) hits")
        for h in cpHits.prefix(15) { log("   cp: \(h)") }

        var candidates = telHits.filter { !$0.hasSuffix(".cpbitmap") }
        candidates.append(contentsOf: [
            "/private/var/mobile/Library/Caches/TelephonyUI-9",
            "/private/var/mobile/Library/Caches/TelephonyUI-10",
            "/private/var/mobile/Library/Caches/TelephonyUI-8",
            "/private/var/mobile/Library/Caches/TelephonyUI-7",
            "/private/var/mobile/Library/Caches/TelephonyUI-11"
        ])
        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            let g = hd_fid_grant(path) as? [AnyHashable: Any] ?? [:]
            let ok = g["ok"] as? Bool ?? false
            let resolved = g["resolved"] as? String ?? ""
            log("[Passcode] probe \(path) -> ok=\(ok) token=\(g["tokenClass"] ?? "none")")
            if ok, !resolved.isEmpty {
                let entries = (hd_list(resolved) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
                let cpFiles = entries
                    .filter { !($0["isDir"] as? Bool ?? false) }
                    .compactMap { $0["name"] as? String }
                    .filter { $0.lowercased().hasSuffix(".cpbitmap") }
                    .sorted()
                if !cpFiles.isEmpty {
                    log("[Passcode] FOUND \(resolved) with \(cpFiles.count) .cpbitmap files")
                    return PasscodeScanResult(dirPath: resolved, files: cpFiles)
                }
            }
        }
        log("[Passcode] No TelephonyUI-* cache directory found on this iOS build")
        return nil
    }

    private static func backupDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("passcode_backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func digitForFilename(_ name: String) -> Int? {
        let base = (name as NSString).lastPathComponent.lowercased()
        // Matches: "0.png", "en-0---white.cpbitmap", "en-0---white.png", "0-big.png", "ru-0---white.cpbitmap"
        if let first = base.first, let d = Int(String(first)), d >= 0 && d <= 9 {
            return d
        }
        let parts = base.split(separator: "-")
        for p in parts {
            if p.count == 1, let d = Int(p), d >= 0 && d <= 9 {
                return d
            }
        }
        return nil
    }

    private static func renderResizedPNG(_ data: Data, width: Int, height: Int) -> Data? {
        guard let img = UIImage(data: data), width > 0, height > 0 else { return nil }
        let targetSize = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let out = renderer.image { _ in
            let scale = max(targetSize.width / img.size.width, targetSize.height / img.size.height)
            let w = img.size.width * scale
            let h = img.size.height * scale
            let x = (targetSize.width - w) / 2.0
            let y = (targetSize.height - h) / 2.0
            img.draw(in: CGRect(x: x, y: y, width: w, height: h))
        }
        return out.pngData()
    }

    static func installPassthm(fileURL: URL, log: (String) -> Void) -> (ok: Bool, replaced: Int, message: String) {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }

        guard let zipData = try? Data(contentsOf: fileURL) else {
            return (false, 0, "Не удалось прочитать \(fileURL.lastPathComponent)")
        }
        log("[Passcode] Loaded \(fileURL.lastPathComponent) (\(zipData.count) B)")

        let entries: [ZipEntry]
        do {
            entries = try SimpleZip.extractEntries(from: zipData)
        } catch {
            return (false, 0, error.localizedDescription)
        }
        log("[Passcode] Parsed \(entries.count) entries from .passthm")

        guard let scan = scanTelephonyUI(log: log), !scan.files.isEmpty else {
            return (false, 0, "На этой iOS папка TelephonyUI-* не найдена (см. лог)")
        }

        // Map digit (0..9) -> (isCPBitmap, Data)
        var themeMap: [Int: (Bool, Data)] = [:]
        for e in entries where !e.isDirectory {
            let lower = e.path.lowercased()
            if lower.hasSuffix(".cpbitmap"), let d = digitForFilename(e.path) {
                themeMap[d] = (true, e.data)
            } else if (lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")),
                      let d = digitForFilename(e.path),
                      themeMap[d] == nil {
                themeMap[d] = (false, e.data)
            }
        }
        log("[Passcode] Mapped \(themeMap.count) digit assets from .passthm: \(themeMap.keys.sorted())")
        guard !themeMap.isEmpty else {
            return (false, 0, "В .passthm не найдено картинок цифр (0..9)")
        }

        let bDir = backupDir()
        var replaced = 0

        for fname in scan.files {
            guard let digit = digitForFilename(fname), let (isCP, rawData) = themeMap[digit] else { continue }
            let targetPath = scan.dirPath + "/" + fname

            // Backup original once
            let bURL = bDir.appendingPathComponent(fname)
            if !FileManager.default.fileExists(atPath: bURL.path) {
                let rd = hd_read(targetPath, 0, 10_000_000) as? [AnyHashable: Any] ?? [:]
                if let orig = rd["data"] as? Data {
                    try? orig.write(to: bURL)
                    log("[Passcode] Backed up \(fname) (\(orig.count) B)")
                }
            }

            let finalData: Data
            if isCP {
                finalData = rawData
            } else {
                // Detect target cpbitmap dimensions
                let sz = hd_cpbitmap_size(targetPath) as? [AnyHashable: Any] ?? [:]
                let w = (sz["width"] as? Int ?? 0) > 0 ? (sz["width"] as! Int) : 225
                let h = (sz["height"] as? Int ?? 0) > 0 ? (sz["height"] as! Int) : 225
                guard let resizedPNG = renderResizedPNG(rawData, width: w, height: h) else {
                    log("[Passcode] Failed to resize image for digit \(digit)")
                    continue
                }
                let conv = hd_png_to_cpbitmap(resizedPNG) as? [AnyHashable: Any] ?? [:]
                guard (conv["ok"] as? Bool ?? false), let cp = conv["data"] as? Data else {
                    log("[Passcode] CPBitmap convert failed for \(fname): \(conv["error"] ?? "?")")
                    continue
                }
                finalData = cp
            }

            let wr = hd_write(targetPath, finalData) as? [AnyHashable: Any] ?? [:]
            if wr["ok"] as? Bool ?? false {
                replaced += 1
                log("[Passcode] Wrote \(fname) (\(finalData.count) B)")
            } else {
                log("[Passcode] Write FAILED \(fname): \(wr["error"] ?? "?")")
            }
        }

        return (replaced > 0, replaced, replaced > 0 ? "Заменено \(replaced) кнопок пинкода! Перезагрузи iPhone." : "Не удалось записать кнопки (см. лог)")
    }

    static func restorePasscode(log: (String) -> Void) -> String {
        guard let scan = scanTelephonyUI(log: log) else {
            return "Папка TelephonyUI-* не найдена"
        }
        let bDir = backupDir()
        var restored = 0
        for fname in scan.files {
            let bURL = bDir.appendingPathComponent(fname)
            guard let orig = try? Data(contentsOf: bURL) else { continue }
            let wr = hd_write(scan.dirPath + "/" + fname, orig) as? [AnyHashable: Any] ?? [:]
            if wr["ok"] as? Bool ?? false { restored += 1 }
        }
        log("[Passcode] Restored \(restored) original .cpbitmap files")
        return restored > 0 ? "Откачено \(restored) кнопок! Перезагрузи iPhone." : "Бэкапов пока нет"
    }
}
