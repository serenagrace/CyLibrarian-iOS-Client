import BackgroundTasks
import CryptoKit
import Foundation
import Photos
import SQLite3

enum FileDigest {
    static func sha256(_ file: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var digest = SHA256()
        while let data = try input.read(upToCount: 65536), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func validName(_ name: String) -> Bool {
        let suffix = URL(fileURLWithPath: name).pathExtension.lowercased()
        return !name.contains("/") && !name.contains("\\") && name.utf8.count <= 160
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && ["jpg", "jpeg", "jfif", "png", "gif", "webp", "bmp", "tif", "tiff",
                "heic", "heif", "avif", "crw", "svg", "mp4", "mov", "m4v", "mkv",
                "avi", "webm", "3gp", "wmv"].contains(suffix)
    }
}

struct BackupEntry {
    var discovered: Double
    var digest: String
    var checked: Double
}

final class BackupLedger {
    private var database: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw CanalaveError.response
        }
        guard sqlite3_exec(database, """
            CREATE TABLE IF NOT EXISTS assets(
                key TEXT PRIMARY KEY, version REAL NOT NULL, discovered REAL NOT NULL,
                digest TEXT NOT NULL, checked REAL NOT NULL)
            """, nil, nil, nil) == SQLITE_OK else { throw CanalaveError.response }
    }

    deinit { sqlite3_close(database) }

    func entry(key: String, version: Double, now: Double) throws -> BackupEntry {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, "SELECT discovered,digest,checked FROM assets WHERE key=? AND version=?", -1, &statement, nil) == SQLITE_OK else {
            throw CanalaveError.response
        }
        sqlite3_bind_text(statement, 1, key, -1, transient)
        sqlite3_bind_double(statement, 2, version)
        if sqlite3_step(statement) == SQLITE_ROW {
            return BackupEntry(
                discovered: sqlite3_column_double(statement, 0),
                digest: String(cString: sqlite3_column_text(statement, 1)),
                checked: sqlite3_column_double(statement, 2)
            )
        }
        let entry = BackupEntry(discovered: now, digest: "", checked: 0)
        try save(entry, key: key, version: version)
        return entry
    }

    func save(_ entry: BackupEntry, key: String, version: Double) throws {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, """
            INSERT INTO assets(key,version,discovered,digest,checked) VALUES (?,?,?,?,?)
            ON CONFLICT(key) DO UPDATE SET version=excluded.version,discovered=excluded.discovered,
                digest=excluded.digest,checked=excluded.checked
            """, -1, &statement, nil) == SQLITE_OK else { throw CanalaveError.response }
        sqlite3_bind_text(statement, 1, key, -1, transient)
        sqlite3_bind_double(statement, 2, version)
        sqlite3_bind_double(statement, 3, entry.discovered)
        sqlite3_bind_text(statement, 4, entry.digest, -1, transient)
        sqlite3_bind_double(statement, 5, entry.checked)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw CanalaveError.response }
    }
}

struct PhotoAlbum: Identifiable {
    let id: String
    let name: String
    let count: Int
}

enum PhotoLibrary {
    static func albums() -> [PhotoAlbum] {
        var result: [PhotoAlbum] = []
        for type in [PHAssetCollectionType.album, .smartAlbum] {
            PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
                .enumerateObjects { album, _, _ in
                    result.append(PhotoAlbum(id: album.localIdentifier, name: album.localizedTitle ?? "Album",
                                             count: PHAsset.fetchAssets(in: album, options: nil).count))
                }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func assets(_ configuration: Configuration) -> [PHAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: configuration.includeVideos
            ? "mediaType == %d OR mediaType == %d" : "mediaType == %d",
            argumentArray: configuration.includeVideos
                ? [PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue]
                : [PHAssetMediaType.image.rawValue])
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        var found: [String: PHAsset] = [:]
        if configuration.allAlbums {
            PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in found[asset.localIdentifier] = asset }
        } else {
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: configuration.albumIDs, options: nil)
                .enumerateObjects { album, _, _ in
                    PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in
                        found[asset.localIdentifier] = asset
                    }
                }
        }
        return found.values.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
    }

    static func export(_ asset: PHAsset) async throws -> (URL, String) {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred: PHAssetResourceType = asset.mediaType == .video ? .fullSizeVideo : .fullSizePhoto
        let fallback: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
        guard let resource = resources.first(where: { $0.type == preferred })
            ?? resources.first(where: { $0.type == fallback }),
            FileDigest.validName(resource.originalFilename)
        else { throw CanalaveError.response }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
            try Task.checkCancellation()
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 2 * 1024 * 1024 * 1024 else { throw CanalaveError.oversized }
            return (url, resource.originalFilename)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}

actor BackupEngine {
    func scan(configuration: Configuration, update: @escaping @Sendable (String) async -> Void) async throws {
        let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard permission == .authorized || permission == .limited else { throw CanalaveError.configuration }
        let origin = try PortalAddress.validate(configuration.origin)
        guard !configuration.contributor.isEmpty else { throw CanalaveError.configuration }
        let password = configuration.passwordFree ? "" : String(data: Vault.read(Vault.account("password", origin: configuration.origin)) ?? Data(), encoding: .utf8) ?? ""
        let api = ArchiveAPI(origin: origin, password: password, certificate: Vault.read(Vault.account("certificate", origin: configuration.origin)))
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            .appendingPathComponent("Backup", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var location = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: directory.path)
        let ledger = try BackupLedger(url: directory.appendingPathComponent("photos.sqlite"))
        let assets = PhotoLibrary.assets(configuration)
        var uploaded = 0, existing = 0, delayed = 0, unavailable = 0
        do {
            for (index, asset) in assets.enumerated() {
                try Task.checkCancellation()
                let now = Date().timeIntervalSince1970
                let version = (asset.modificationDate ?? asset.creationDate ?? .distantPast).timeIntervalSince1970
                let key = PortalTLS.digest(Data("\(origin.absoluteString)\n\(configuration.contributor)\n\(asset.localIdentifier)".utf8))
                var entry = try ledger.entry(key: key, version: version, now: now)
                if now - entry.checked < 86400 { existing += 1; continue }
                await update("Scanning \(index + 1) of \(assets.count). Queued \(uploaded), existing \(existing), delayed \(delayed).")
                if now - entry.discovered < configuration.delayHours * 3600 { delayed += 1; continue }
                let exported: (URL, String)
                do { exported = try await PhotoLibrary.export(asset) }
                catch is CancellationError { throw CancellationError() }
                catch { unavailable += 1; continue }
                let (file, name) = exported
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                entry.digest = try FileDigest.sha256(file)
                let state = try await api.post(path: "/canalave/mobile/status", [
                    "sha256": .string(entry.digest), "contributor": .string(configuration.contributor),
                ])
                if state["found"].bool { existing += 1 }
                else {
                    let current = PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).firstObject
                    guard let current, current.modificationDate == asset.modificationDate else { continue }
                    await update("Uploading \(index + 1) of \(assets.count). Queued \(uploaded).")
                    _ = try await api.upload(file: file, name: name, contributor: configuration.contributor,
                                             digest: entry.digest, cellular: configuration.allowCellular)
                    uploaded += 1
                }
                entry.checked = now
                try ledger.save(entry, key: key, version: version)
            }
            await api.close()
            await update("Scan finished. Queued \(uploaded), existing \(existing), delayed \(delayed), unavailable \(unavailable).")
        } catch {
            await api.close()
            throw error
        }
    }
}

@MainActor
final class BackupCoordinator: ObservableObject {
    static let shared = BackupCoordinator()
    static let identifier = "io.serenegrace.cylibrarian.backup"
    @Published var status = "Automatic backup starts paused. Select albums in Settings."
    @Published var running = false
    private var task: Task<Bool, Never>?
    private let engine = BackupEngine()

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            Task { @MainActor in
                let configuration = Configuration.load()
                guard !configuration.paused else { task.setTaskCompleted(success: true); return }
                let work = Task { await shared.scan(configuration) }
                task.expirationHandler = { work.cancel(); Task { @MainActor in shared.cancel() } }
                let success = await work.value
                task.setTaskCompleted(success: success && !work.isCancelled)
                schedule(Configuration.load())
            }
        }
    }

    static func schedule(_ configuration: Configuration) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        guard !configuration.paused, !configuration.origin.isEmpty else { return }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date().addingTimeInterval(max(1, configuration.intervalHours) * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    func cancel() { task?.cancel() }

    func scan(_ configuration: Configuration) async -> Bool {
        if let task { return await task.value }
        running = true
        let work = Task<Bool, Never> {
            do {
                try await engine.scan(configuration: configuration) { text in
                    await MainActor.run { self.status = text }
                }
                return true
            } catch {
                status = error is CancellationError ? "Backup paused." : error.localizedDescription
                return false
            }
        }
        task = work
        let result = await work.value
        task = nil
        running = false
        return result
    }
}
