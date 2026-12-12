import Foundation
import UIKit

struct PasscodeScanResult {
    let dirPath: String
    let files: [String]
}

enum PasscodeThemeInstaller {
    // Exact TelephonyUI-10 filenames used by iOS 18-27 & AirCard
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

    static func grantSystemTelephonyUI(log: (String) -> Void) -> String? {
        // Try direct grant on Caches/TelephonyUI-10, then Caches, then Library root (like Passes/Cards)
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

    static func scanTelephonyUI(log: (String) -> Void) -> PasscodeScanResult? {
        var allDirs: [String] = []
        if let sysDir = grantSystemTelephonyUI(log: log) {
            allDirs.append(sysDir)
        }

        // Also include LocalAuthenticationUIService TelephonyUI-10
        let telHits = hd_search_inodes("TelephonyUI") ?? []
        var seen = Set<String>(allDirs)
        for h in telHits {
            let norm = h.hasPrefix("/private") ? h : "/private" + h
            let dir = (norm.lowercased().hasSuffix(".png") || norm.lowercased().hasSuffix(".cpbitmap"))
                ? (norm as NSString).deletingLastPathComponent
                : norm
            if dir.hasPrefix("/private/var/mobile/Containers") && seen.insert(dir).inserted {
                let g = hd_photos_grant(dir) as? [AnyHashable: Any] ?? [:]
                if g["ok"] as? Bool ?? false, let url = g["url"] as? String, !url.isEmpty {
                    allDirs.append(url)
                }
            }
        }

        guard let primary = allDirs.first else {
            log("[Passcode] No writable TelephonyUI-10 directory found")
            return nil
        }
        let entries = (hd_list(primary) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
        let files = entries.filter { !($0["isDir"] as? Bool ?? false) }.compactMap { $0["name"] as? String }.sorted()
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
        let entries: [ZipEntry]
        do {
            entries = try SimpleZip.extractEntries(from: zipData)
        } catch {
            return (false, 0, error.localizedDescription)
        }

        var pngMap: [Int: Data] = [:]
        for e in entries where !e.isDirectory {
            let lower = e.path.lowercased()
            guard lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg"),
                  let d = digitForFilename(e.path),
                  pngMap[d] == nil else { continue }
            pngMap[d] = e.data
        }
        log("[Passcode] Parsed digits from .passthm: \(pngMap.keys.sorted())")
        guard !pngMap.isEmpty else {
            return (false, 0, "В .passthm не найдено картинок цифр (0..9)")
        }

        // Collect ALL target TelephonyUI-10 dirs (system Library/Caches + LocalAuthenticationUIService)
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

        guard !targetDirs.isEmpty else {
            return (false, 0, "Не удалось открыть ни одну папку TelephonyUI-10 (см. лог)")
        }

        let bDir = backupDir()
        var totalWritten = 0
        let locales = ["ru", "en", "other"]
        let variants = ["white.png", "white-bold.png"]

        for dir in targetDirs {
            log("[Passcode] Writing to \(dir) ...")
            // Backup any existing PNGs first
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

            // Write 225x225 PNGs for ru/en/other + white/white-bold (exact AirCard scheme)
            for (digit, rawImg) in pngMap {
                guard let suffix = digitSuffixes[digit],
                      let resized = renderResizedPNG(rawImg, width: 225, height: 225) else { continue }
                for loc in locales {
                    for v in variants {
                        let fname = "\(loc)-\(suffix)\(v)"
                        let wr = hd_write(dir + "/" + fname, resized) as? [AnyHashable: Any] ?? [:]
                        if wr["ok"] as? Bool ?? false {
                            totalWritten += 1
                        }
                    }
                }
            }
        }

        log("[Passcode] Total PNG files written across \(targetDirs.count) dirs: \(totalWritten)")
        return (totalWritten > 0, totalWritten, totalWritten > 0
            ? "Записано \(totalWritten) файлов в \(targetDirs.count) папок TelephonyUI-10! Перезагрузи iPhone."
            : "Не удалось записать файлы (см. лог)")
    }

    private static func isDirEntry(_ e: [AnyHashable: Any]) -> Bool {
        e["isDir"] as? Bool ?? false
    }

    static func restorePasscode(log: (String) -> Void) -> String {
        var removed = 0
        if let sysDir = grantSystemTelephonyUI(log: log) {
            let entries = (hd_list(sysDir) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
            for e in entries where !isDirEntry(e) {
                let name = e["name"] as? String ?? ""
                if (hd_remove(sysDir + "/" + name) as? [AnyHashable: Any])?["ok"] as? Bool ?? false {
                    removed += 1
                }
            }
        }
        log("[Passcode] Cleared \(removed) cached files from system TelephonyUI-10 (iOS will regenerate defaults)")
        return "Очищено \(removed) файлов кэша пинкода! Перезагрузи iPhone — вернутся стандартные кнопки."
    }
}
