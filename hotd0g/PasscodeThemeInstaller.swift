import Foundation
import UIKit

struct PasscodeScanResult {
    let dirPath: String
    let files: [String]
}

enum PasscodeThemeInstaller {
    static func scanTelephonyUI(log: (String) -> Void) -> PasscodeScanResult? {
        let telHits = hd_search_inodes("TelephonyUI") ?? []
        log("[Passcode] inode search 'TelephonyUI': \(telHits.count) hits")

        // Collect unique TelephonyUI-* directories (normalize /var -> /private/var)
        var dirs: [String] = []
        var seen = Set<String>()
        for h in telHits {
            let norm = h.hasPrefix("/private") ? h : "/private" + h
            let dir: String
            if norm.lowercased().hasSuffix(".png") || norm.lowercased().hasSuffix(".cpbitmap") {
                dir = (norm as NSString).deletingLastPathComponent
            } else {
                dir = norm
            }
            if seen.insert(dir).inserted {
                dirs.append(dir)
            }
        }
        for fallback in [
            "/private/var/mobile/Library/Caches/TelephonyUI-10",
            "/private/var/mobile/Library/Caches/TelephonyUI-9",
            "/private/var/mobile/Library/Caches/TelephonyUI-8"
        ] {
            if seen.insert(fallback).inserted { dirs.append(fallback) }
        }

        for dir in dirs {
            var resolved = ""
            if dir.hasPrefix("/private/var/mobile/Containers") {
                let g = hd_photos_grant(dir) as? [AnyHashable: Any] ?? [:]
                log("[Passcode] photos_grant \(dir) -> ok=\(g["ok"] ?? false) token=\(g["tokenClass"] ?? "none")")
                if g["ok"] as? Bool ?? false { resolved = g["url"] as? String ?? "" }
            } else {
                let g = hd_fid_grant(dir) as? [AnyHashable: Any] ?? [:]
                log("[Passcode] fid_grant \(dir) -> ok=\(g["ok"] ?? false) token=\(g["tokenClass"] ?? "none")")
                if g["ok"] as? Bool ?? false { resolved = g["resolved"] as? String ?? "" }
            }

            guard !resolved.isEmpty else { continue }
            let entries = (hd_list(resolved) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
            let imgFiles = entries
                .filter { !($0["isDir"] as? Bool ?? false) }
                .compactMap { $0["name"] as? String }
                .filter {
                    let l = $0.lowercased()
                    return l.hasSuffix(".png") || l.hasSuffix(".cpbitmap")
                }
                .sorted()
            if !imgFiles.isEmpty {
                log("[Passcode] FOUND \(resolved) with \(imgFiles.count) button files: \(imgFiles.prefix(5).joined(separator: ", "))")
                return PasscodeScanResult(dirPath: resolved, files: imgFiles)
            }
        }
        log("[Passcode] No writable TelephonyUI-* directory found")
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
            return (false, 0, "Папка TelephonyUI-* не найдена (см. лог)")
        }

        // Map digit (0..9) -> Data (prefer PNG for PNG targets, CPBitmap if needed)
        var pngMap: [Int: Data] = [:]
        var cpMap: [Int: Data] = [:]
        for e in entries where !e.isDirectory {
            let lower = e.path.lowercased()
            guard let d = digitForFilename(e.path) else { continue }
            if lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") {
                if pngMap[d] == nil { pngMap[d] = e.data }
            } else if lower.hasSuffix(".cpbitmap") {
                if cpMap[d] == nil { cpMap[d] = e.data }
            }
        }
        log("[Passcode] Theme digits: PNG=\(pngMap.keys.sorted()) CPBitmap=\(cpMap.keys.sorted())")
        guard !pngMap.isEmpty || !cpMap.isEmpty else {
            return (false, 0, "В .passthm не найдено картинок цифр (0..9)")
        }

        let bDir = backupDir()
        var replaced = 0

        for fname in scan.files {
            guard let digit = digitForFilename(fname) else { continue }
            let targetPath = scan.dirPath + "/" + fname
            let targetIsPNG = fname.lowercased().hasSuffix(".png")

            // Backup original once
            let bURL = bDir.appendingPathComponent(fname)
            var origData: Data?
            let rd = hd_read(targetPath, 0, 10_000_000) as? [AnyHashable: Any] ?? [:]
            if let orig = rd["data"] as? Data {
                origData = orig
                if !FileManager.default.fileExists(atPath: bURL.path) {
                    try? orig.write(to: bURL)
                    log("[Passcode] Backed up \(fname) (\(orig.count) B)")
                }
            }

            let finalData: Data
            if targetIsPNG {
                guard let srcImg = pngMap[digit] else { continue }
                var w = 225, h = 225
                if let orig = origData {
                    let (ow, oh) = parsePNGSize(orig)
                    if ow > 0 && oh > 0 { w = ow; h = oh }
                }
                guard let resized = renderResizedPNG(srcImg, width: w, height: h) else { continue }
                finalData = resized
            } else {
                if let cp = cpMap[digit] {
                    finalData = cp
                } else if let srcImg = pngMap[digit] {
                    let sz = hd_cpbitmap_size(targetPath) as? [AnyHashable: Any] ?? [:]
                    let w = (sz["width"] as? Int ?? 0) > 0 ? (sz["width"] as! Int) : 225
                    let h = (sz["height"] as? Int ?? 0) > 0 ? (sz["height"] as! Int) : 225
                    guard let resized = renderResizedPNG(srcImg, width: w, height: h) else { continue }
                    let conv = hd_png_to_cpbitmap(resized) as? [AnyHashable: Any] ?? [:]
                    guard (conv["ok"] as? Bool ?? false), let cp = conv["data"] as? Data else { continue }
                    finalData = cp
                } else {
                    continue
                }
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
        log("[Passcode] Restored \(restored) original button files")
        return restored > 0 ? "Откачено \(restored) кнопок! Перезагрузи iPhone." : "Бэкапов пока нет"
    }
}
