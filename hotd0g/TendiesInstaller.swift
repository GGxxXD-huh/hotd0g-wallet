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

    // Valid NSKeyedArchiver bplist for PRPosterRenderingConfiguration(depthEffectDisabled: false, parallaxEnabled: false)
    private static let depthEnabledRenderingConfigB64 =
        "YnBsaXN0MDDUAQIDBAUGBwpZJGFyY2hpdmVyWCR2ZXJzaW9uVCR0b3BYJG9iamVjdHNfEA9OU0tleWVkQXJjaGl2ZXISAAGGoNEICVRyb290gAGjCwwSVSRudWxs0w0ODxAREVYkY2xhc3NfEBNkZXB0aEVmZmVjdERpc2FibGVkXxAPcGFyYWxsYXhFbmFibGVkgAII0hMUFRZYJGNsYXNzZXNaJGNsYXNzbmFtZaIWF18QHlBSUG9zdGVyUmVuZGVyaW5nQ29uZmlndXJhdGlvblhOU09iamVjdAgRGyQpMkRJTFFTV11ka4GTlZabpK+y0wAAAAAAAAEBAAAAAAAAABgAAAAAAAAAAAAAAAAAAADc"

    private static func refreshPosterBoardPreferences(fromDescriptorsPath descriptors: String, log: (String) -> Void) {
        // Walk back from .../Library/Application Support/PRBPosterExtensionDataStore/... to .../Library/Preferences
        guard let r = descriptors.range(of: "/Library/Application Support/PRBPosterExtensionDataStore") else { return }
        let containerRoot = String(descriptors[..<r.lowerBound])
        let prefsDir = containerRoot + "/Library/Preferences"
        _ = hd_mkdir(prefsDir)
        let prefsPath = prefsDir + "/com.apple.PosterBoard.unprotectedUserDefaults.plist"

        var dict: [String: Any] = [:]
        if let res = hd_read_plist(prefsPath) as? [AnyHashable: Any],
           let existing = res["plist"] as? [String: Any] {
            dict = existing
        }
        dict["PBF_LOCALE_DID_CHANGE"] = true
        if let plistData = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) {
            let wr = hd_write(prefsPath, plistData) as? [AnyHashable: Any] ?? [:]
            log("[PosterBoard] Updated unprotectedUserDefaults (PBF_LOCALE_DID_CHANGE=true): ok=\(wr["ok"] ?? false)")
        }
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
        var touchedVersionDirs = Set<String>()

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

            // Track versions/<N> folders so we can inject renderingConfiguration.plist (depthEffectDisabled=false)
            if let vRange = destPath.range(of: "/versions/") {
                let after = destPath[vRange.upperBound...]
                if let slash = after.firstIndex(of: "/") {
                    let verDir = String(destPath[..<slash])
                    touchedVersionDirs.insert(verDir)
                }
            }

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

        // Inject renderingConfiguration.plist with depthEffectDisabled = false into each descriptor version folder
        if let rcData = Data(base64Encoded: depthEnabledRenderingConfigB64) {
            for verDir in touchedVersionDirs {
                let rcPath = verDir + "/com.apple.posterkit.provider.instance.renderingConfiguration.plist"
                let wr = hd_write(rcPath, rcData) as? [AnyHashable: Any] ?? [:]
                log("[Tendies] Depth config -> \(rcPath): ok=\(wr["ok"] ?? false)")
            }
        }

        // Force PosterBoard to reload descriptors & depth metadata
        refreshPosterBoardPreferences(fromDescriptorsPath: descriptorsRoot, log: log)

        log("[Tendies] Installed \(written) files into \(descriptorsRoot) (depth configs: \(touchedVersionDirs.count))")
        return (written > 0, written, written > 0 ? "Записано \(written) файлов + Depth Effect включён!" : "Файлы не записались (см. лог)")
    }
}
