import Foundation
import Compression

struct ZipEntry {
    let path: String
    let isDirectory: Bool
    let data: Data
}

enum SimpleZip {
    static func extractEntries(from zipData: Data) throws -> [ZipEntry] {
        let bytes = [UInt8](zipData)
        let count = bytes.count
        guard count >= 22 else { throw NSError(domain: "SimpleZip", code: 1, userInfo: [NSLocalizedDescriptionKey: "Файл слишком маленький для ZIP"]) }

        // Find End of Central Directory (0x06054b50)
        var eocdOffset = -1
        let minSearch = max(0, count - 65557)
        for i in stride(from: count - 22, through: minSearch, by: -1) {
            if bytes[i] == 0x50 && bytes[i+1] == 0x4b && bytes[i+2] == 0x05 && bytes[i+3] == 0x06 {
                eocdOffset = i
                break
            }
        }
        guard eocdOffset >= 0 else {
            throw NSError(domain: "SimpleZip", code: 2, userInfo: [NSLocalizedDescriptionKey: "Не найден ZIP EOCD — файл не является .tendies/.zip"])
        }

        let cdEntries = Int(readUInt16(bytes, eocdOffset + 10))
        var cdOffset = Int(readUInt32(bytes, eocdOffset + 16))
        var results: [ZipEntry] = []

        for _ in 0..<cdEntries {
            guard cdOffset + 46 <= count,
                  bytes[cdOffset] == 0x50 && bytes[cdOffset+1] == 0x4b && bytes[cdOffset+2] == 0x01 && bytes[cdOffset+3] == 0x02 else {
                break
            }
            let method = readUInt16(bytes, cdOffset + 10)
            let compSize = Int(readUInt32(bytes, cdOffset + 20))
            let uncompSize = Int(readUInt32(bytes, cdOffset + 24))
            let nameLen = Int(readUInt16(bytes, cdOffset + 28))
            let extraLen = Int(readUInt16(bytes, cdOffset + 30))
            let commentLen = Int(readUInt16(bytes, cdOffset + 32))
            let localHeaderOffset = Int(readUInt32(bytes, cdOffset + 42))

            let nameStart = cdOffset + 46
            guard nameStart + nameLen <= count else { break }
            let name = String(bytes: bytes[nameStart..<(nameStart + nameLen)], encoding: .utf8) ?? ""
            cdOffset = nameStart + nameLen + extraLen + commentLen

            if name.isEmpty || name.hasPrefix("__MACOSX/") || name.contains("..") { continue }
            if name.hasSuffix("/") {
                results.append(ZipEntry(path: name, isDirectory: true, data: Data()))
                continue
            }

            guard localHeaderOffset + 30 <= count,
                  bytes[localHeaderOffset] == 0x50 && bytes[localHeaderOffset+1] == 0x4b && bytes[localHeaderOffset+2] == 0x03 && bytes[localHeaderOffset+3] == 0x04 else {
                continue
            }
            let lNameLen = Int(readUInt16(bytes, localHeaderOffset + 26))
            let lExtraLen = Int(readUInt16(bytes, localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + lNameLen + lExtraLen
            guard dataStart + compSize <= count else { continue }

            let rawSlice = Data(bytes[dataStart..<(dataStart + compSize)])
            if method == 0 {
                results.append(ZipEntry(path: name, isDirectory: false, data: rawSlice))
            } else if method == 8 {
                let dstCapacity = max(uncompSize, 64)
                let decoded = inflateRaw(rawSlice, expectedSize: dstCapacity)
                results.append(ZipEntry(path: name, isDirectory: false, data: decoded))
            }
        }
        return results
    }

    private static func inflateRaw(_ src: Data, expectedSize: Int) -> Data {
        guard !src.isEmpty else { return Data() }
        var dstSize = max(expectedSize, src.count * 4)
        for _ in 0..<4 {
            var dst = Data(count: dstSize)
            let decodedSize = src.withUnsafeBytes { srcPtr in
                dst.withUnsafeMutableBytes { dstPtr in
                    compression_decode_buffer(
                        dstPtr.bindMemory(to: UInt8.self).baseAddress!,
                        dstSize,
                        srcPtr.bindMemory(to: UInt8.self).baseAddress!,
                        src.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decodedSize > 0 && decodedSize < dstSize {
                dst.count = decodedSize
                return dst
            }
            dstSize *= 2
        }
        return Data()
    }

    private static func readUInt16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o+1]) << 8)
    }

    private static func readUInt32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o+1]) << 8) | (UInt32(b[o+2]) << 16) | (UInt32(b[o+3]) << 24)
    }
}

enum TendiesInstaller {
    static func findPosterBoardDescriptors(log: (String) -> Void) -> String? {
        // 1. Fast & exact: search inode map for PRBPosterExtensionDataStore / CollectionsPoster
        let prbHits = hd_search_inodes("PRBPosterExtensionDataStore") ?? []
        log("[PosterBoard] inode search 'PRBPosterExtensionDataStore': \(prbHits.count) hits")
        for h in prbHits.prefix(15) { log("   prb: \(h)") }

        let colHits = hd_search_inodes("CollectionsPoster") ?? []
        log("[PosterBoard] inode search 'CollectionsPoster': \(colHits.count) hits")
        for h in colHits.prefix(15) { log("   col: \(h)") }

        // Find the PRBPosterExtensionDataStore root from hits
        var dataStorePath: String?
        for h in (colHits + prbHits) {
            let norm = h.hasPrefix("/private") ? h : "/private" + h
            if let r = norm.range(of: "PRBPosterExtensionDataStore") {
                dataStorePath = String(norm[..<r.upperBound])
                break
            }
        }

        // Fallback: scan /private/var/mobile/Containers/Data/Application for PRBPosterExtensionDataStore
        if dataStorePath == nil {
            let appsRoot = "/private/var/mobile/Containers/Data/Application"
            let grant = hd_photos_grant(appsRoot) as? [AnyHashable: Any] ?? [:]
            if (grant["ok"] as? Bool ?? false), let resolved = grant["url"] as? String, !resolved.isEmpty {
                let entries = (hd_list(resolved) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
                for e in entries where (e["isDir"] as? Bool ?? false) {
                    let name = e["name"] as? String ?? ""
                    guard !name.isEmpty, name != ".", name != ".." else { continue }
                    let candidate = resolved + "/" + name + "/Library/Application Support/PRBPosterExtensionDataStore"
                    let st = hd_status(candidate) as? [AnyHashable: Any] ?? [:]
                    if st["exists"] as? Bool ?? false {
                        dataStorePath = "/private/var/mobile/Containers/Data/Application/" + name + "/Library/Application Support/PRBPosterExtensionDataStore"
                        log("[PosterBoard] Found via directory scan: \(dataStorePath!)")
                        break
                    }
                }
            }
        }

        guard let dsCanonical = dataStorePath else {
            log("[PosterBoard] PRBPosterExtensionDataStore not found anywhere")
            return nil
        }

        // Grant RW access to PRBPosterExtensionDataStore (photos_grant for Containers, fid_grant for Library)
        var grantedDS = ""
        if dsCanonical.hasPrefix("/private/var/mobile/Containers") {
            let g = hd_photos_grant(dsCanonical) as? [AnyHashable: Any] ?? [:]
            log("[PosterBoard] photos_grant \(dsCanonical) -> ok=\(g["ok"] ?? false) token=\(g["tokenClass"] ?? "none")")
            if g["ok"] as? Bool ?? false { grantedDS = g["url"] as? String ?? "" }
        } else {
            let g = hd_fid_grant(dsCanonical) as? [AnyHashable: Any] ?? [:]
            log("[PosterBoard] fid_grant \(dsCanonical) -> ok=\(g["ok"] ?? false) token=\(g["tokenClass"] ?? "none")")
            if g["ok"] as? Bool ?? false { grantedDS = g["resolved"] as? String ?? "" }
        }

        guard !grantedDS.isEmpty else {
            log("[PosterBoard] Failed to grant access to \(dsCanonical)")
            return nil
        }

        let dsEntries = (hd_list(grantedDS) as? [AnyHashable: Any])?["entries"] as? [[AnyHashable: Any]] ?? []
        let versions = dsEntries
            .filter { $0["isDir"] as? Bool ?? false }
            .compactMap { $0["name"] as? String }
            .filter { Int($0) != nil }
            .sorted { (Int($0) ?? 0) > (Int($1) ?? 0) }

        log("[PosterBoard] DataStore versions: \(versions.joined(separator: ", "))")
        guard let latestVer = versions.first else {
            log("[PosterBoard] No numeric DataStore version folder found")
            return nil
        }

        let descriptors = grantedDS + "/" + latestVer + "/Extensions/com.apple.WallpaperKit.CollectionsPoster/descriptors"
        _ = hd_mkdir(descriptors)
        let st = hd_status(descriptors) as? [AnyHashable: Any] ?? [:]
        log("[PosterBoard] descriptors path: \(descriptors) W_OK=\(st["writable"] as? Bool ?? false)")
        return descriptors
    }

    static func installTendies(fileURL: URL, log: (String) -> Void) -> (ok: Bool, filesWritten: Int, message: String) {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }

        guard let zipData = try? Data(contentsOf: fileURL) else {
            return (false, 0, "Не удалось прочитать файл \(fileURL.lastPathComponent)")
        }
        log("[Tendies] Loaded \(fileURL.lastPathComponent) (\(zipData.count) B)")

        let entries: [ZipEntry]
        do {
            entries = try SimpleZip.extractEntries(from: zipData)
        } catch {
            return (false, 0, error.localizedDescription)
        }
        log("[Tendies] Parsed \(entries.count) ZIP entries")
        guard !entries.isEmpty else {
            return (false, 0, "Архив пустой или не поддерживается")
        }

        guard let descriptorsRoot = findPosterBoardDescriptors(log: log) else {
            return (false, 0, "Не найден контейнер PosterBoard (см. лог)")
        }

        // Normalize paths inside .tendies (strip leading descriptors/ or descriptor/ if present)
        let folderName = UUID().uuidString.uppercased()
        let hasDescriptorWrapper = entries.contains { $0.path.lowercased().contains("descriptors/") }
        var written = 0

        for entry in entries {
            var rel = entry.path
            if hasDescriptorWrapper, let range = rel.range(of: "descriptors/", options: .caseInsensitive) {
                rel = String(rel[range.upperBound...])
            } else if rel.lowercased().hasPrefix("descriptor/") {
                rel = String(rel.dropFirst("descriptor/".count))
            }
            if rel.isEmpty { continue }

            // If archive has files at root without a UUID subfolder, wrap in a new UUID folder
            let targetRel = rel.contains("/") ? rel : "\(folderName)/\(rel)"
            let destPath = descriptorsRoot + "/" + targetRel

            if entry.isDirectory {
                _ = hd_mkdir(destPath)
            } else {
                let parent = (destPath as NSString).deletingLastPathComponent
                _ = hd_mkdir(parent)
                let wr = hd_write(destPath, entry.data) as? [AnyHashable: Any] ?? [:]
                if wr["ok"] as? Bool ?? false {
                    written += 1
                } else {
                    log("[Tendies] Write failed for \(targetRel): \(wr["error"] ?? "?")")
                }
            }
        }

        log("[Tendies] Installed \(written) files into \(descriptorsRoot)")
        return (written > 0, written, written > 0 ? "Записано \(written) файлов в PosterBoard!" : "Файлы не записались (см. лог)")
    }
}
