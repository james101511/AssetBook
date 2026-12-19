import SwiftUI

// Mac → iPhone 單向同步，不需要伺服器或資料庫：
// Mac 存檔時多放一份到 iCloud Drive/AssetBook/，iPhone 只讀那一份、永遠不寫回去。
// Mac 的正本仍在 Application Support，iCloud 出問題也不會影響它。

#if os(macOS)

/// Mac 端：把資料檔（和自訂圖示）放一份到 iCloud Drive
@MainActor @Observable
final class PhoneSync {
    static let shared = PhoneSync()

    /// 只存在這台 Mac，不寫進資料檔。預設關閉：沒打開就不會有任何資料離開這台電腦
    var isEnabled = UserDefaults.standard.bool(forKey: "phoneSyncEnabled") {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "phoneSyncEnabled") }
    }
    private(set) var lastPublished: Date?
    private(set) var errorMessage: String?

    @ObservationIgnored private let queue = DispatchQueue(label: "assetbook.phone-sync", qos: .utility)

    /// 可用環境變數 ASSETBOOK_CLOUD_DIR 指定其他資料夾（測試用）。
    /// 用測試資料執行時如果沒指定就不同步，避免蓋掉真的那一份
    nonisolated static var folder: URL? {
        let env = ProcessInfo.processInfo.environment
        if let custom = env["ASSETBOOK_CLOUD_DIR"] { return URL(fileURLWithPath: custom, isDirectory: true) }
        if env["ASSETBOOK_DATA_DIR"] != nil { return nil }
        return iCloudDrive.appending(path: "AssetBook", directoryHint: .isDirectory)
    }

    nonisolated private static var iCloudDrive: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
    }

    func publish(_ data: StoredData) {
        guard isEnabled, let folder = Self.folder else { return }
        // 照順序一次寫一份，最後留下的一定是最新的
        queue.async {
            let result = Result { try Self.write(data, to: folder) }
            Task { @MainActor in
                switch result {
                case .success: self.lastPublished = .now; self.errorMessage = nil
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    nonisolated private static func write(_ data: StoredData, to folder: URL) throws {
        let fm = FileManager.default
        if ProcessInfo.processInfo.environment["ASSETBOOK_CLOUD_DIR"] == nil, !fm.fileExists(atPath: iCloudDrive.path) {
            throw SyncError.noICloudDrive
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try put(try Persistence.encoder.encode(data), at: folder.appending(path: "data.json"))

        // 自訂圖示只存在 Mac 上，手機沒辦法自己下載，所以一起放過去
        let logos = (try? fm.contentsOfDirectory(at: IconLoader.directory, includingPropertiesForKeys: nil)) ?? []
        let custom = logos.filter { $0.lastPathComponent.hasPrefix("custom-") }
        guard !custom.isEmpty else { return }
        let dest = folder.appending(path: "logos", directoryHint: .isDirectory)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for f in custom { try put(try Data(contentsOf: f), at: dest.appending(path: f.lastPathComponent)) }
    }

    /// 內容一樣就不重寫，省得 iCloud 一直上傳
    nonisolated private static func put(_ data: Data, at url: URL) throws {
        if let old = try? Data(contentsOf: url), old == data { return }
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { url in
            do { try data.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let error = coordError ?? writeError { throw error }
    }
}

#else

/// iPhone 端：讀使用者選的 iCloud Drive 資料夾，存一份在手機上（離線也能看），只讀不寫
@MainActor @Observable
final class PhoneSync {
    static let shared = PhoneSync()

    private(set) var isLinked = UserDefaults.standard.data(forKey: bookmarkKey) != nil
    private(set) var isSyncing = false
    private(set) var errorMessage: String?
    /// 上次成功讀到資料的時間
    private(set) var lastChecked = UserDefaults.standard.object(forKey: checkedKey) as? Date
    /// Mac 上次改動資料的時間
    private(set) var sourceDate = UserDefaults.standard.object(forKey: sourceKey) as? Date

    private static let bookmarkKey = "syncFolderBookmark"
    private static let checkedKey = "syncLastChecked"
    private static let sourceKey = "syncSourceDate"

    private struct Payload {
        var stored: StoredData
        var raw: Data
        var modified: Date?
        var logos: [String: Data]
    }

    /// 第一次連接：讀得到資料才記住這個資料夾
    func link(_ folder: URL, store: PortfolioStore) async {
        await run(store: store) {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let payload = try Self.read(folder)
            return (payload, try folder.bookmarkData())
        }
    }

    /// 重新讀取；失敗時保留手機上原本的資料
    func refresh(store: PortfolioStore) async {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        await run(store: store) {
            var stale = false
            let folder = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let payload = try Self.read(folder)
            return (payload, stale ? try? folder.bookmarkData() : nil)
        }
    }

    /// 取消連接，並刪掉手機上的資料。iCloud 和 Mac 上的不受影響
    func unlink(store: PortfolioStore) {
        for key in [Self.bookmarkKey, Self.checkedKey, Self.sourceKey] { UserDefaults.standard.removeObject(forKey: key) }
        isLinked = false
        lastChecked = nil
        sourceDate = nil
        errorMessage = nil
        try? FileManager.default.removeItem(at: Persistence.default.directory)
        store.applySynced(nil)
    }

    private func run(store: PortfolioStore, _ work: @escaping @Sendable () throws -> (Payload, Data?)) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        // 檔案還沒下載時會等 iCloud，不能卡住畫面
        let result = await Task.detached(priority: .userInitiated) { Result { try work() } }.value
        switch result {
        case .success(let (payload, bookmark)):
            if let bookmark { UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey) }
            isLinked = true
            errorMessage = nil
            lastChecked = .now
            sourceDate = payload.modified
            UserDefaults.standard.set(lastChecked, forKey: Self.checkedKey)
            UserDefaults.standard.set(sourceDate, forKey: Self.sourceKey)
            if saveCache(payload) { store.applySynced(payload.stored) }
        case .failure(let error):
            errorMessage = (error as? SyncError)?.errorDescription ?? "讀不到 iCloud 的資料：\(error.localizedDescription)"
        }
    }

    /// 存在手機上，離線時也能看；手機鎖定時檔案是加密的。內容沒變就回傳 false
    private func saveCache(_ payload: Payload) -> Bool {
        let fm = FileManager.default
        let cache = Persistence.default
        try? fm.createDirectory(at: cache.directory, withIntermediateDirectories: true)
        var changed = (try? Data(contentsOf: cache.fileURL)) != payload.raw
        if changed { try? payload.raw.write(to: cache.fileURL, options: [.atomic, .completeFileProtection]) }
        if !payload.logos.isEmpty {
            try? fm.createDirectory(at: IconLoader.directory, withIntermediateDirectories: true)
            var newIcons = false
            for (name, data) in payload.logos {
                let url = IconLoader.directory.appending(path: name)
                guard (try? Data(contentsOf: url)) != data else { continue }
                try? data.write(to: url, options: .atomic)
                newIcons = true
            }
            if newIcons { IconLoader.shared.reload(); changed = true }
        }
        return changed
    }

    nonisolated private static func read(_ folder: URL) throws -> Payload {
        // 直接選了 iCloud Drive 最外層也找得到
        let nested = folder.appending(path: "AssetBook", directoryHint: .isDirectory)
        for dir in [folder, nested] {
            let file = dir.appending(path: "data.json")
            guard let raw = try? coordinatedRead(file) else { continue }
            guard let stored = try? Persistence.decoder.decode(StoredData.self, from: raw) else { throw SyncError.unreadable }
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            var logos: [String: Data] = [:]
            for a in stored.accounts where a.icon == .custom {
                let name = "custom-\(a.id.uuidString).png"
                logos[name] = try? coordinatedRead(dir.appending(path: "logos/\(name)"))
            }
            return Payload(stored: stored, raw: raw, modified: modified, logos: logos)
        }
        throw SyncError.notFound
    }

    /// 透過 NSFileCoordinator 讀：檔案只在雲端時會先下載，也不會讀到寫一半的內容
    nonisolated private static func coordinatedRead(_ url: URL) throws -> Data {
        var coordError: NSError?
        var result: Result<Data, Error> = .failure(SyncError.notFound)
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordError { throw coordError }
        return try result.get()
    }
}

#endif

enum SyncError: LocalizedError {
    case noICloudDrive, notFound, unreadable

    var errorDescription: String? {
        switch self {
        case .noICloudDrive: "這台 Mac 沒有開啟 iCloud 雲碟。請到「系統設定 › Apple 帳號 › iCloud」打開。"
        case .notFound: "讀不到 AssetBook 的資料。請確認手機有網路、Mac 已打開「同步到 iPhone」，並選到 iCloud 雲碟裡的「AssetBook」資料夾。"
        case .unreadable: "資料檔的格式讀不懂，可能是 Mac 的版本比較新，請更新手機上的 App。"
        }
    }
}
