import SwiftUI
import Observation

extension EnvironmentValues {
    /// 預設值就是共用的 store：macOS 上部分容器（側邊欄分頁、工具列、sheet）
    /// 不會把 environment 往下傳，有預設值就不會因此崩潰，而且仍是同一份資料。
    var portfolio: PortfolioStore {
        get { self[PortfolioKey.self] }
        set { self[PortfolioKey.self] = newValue }
    }
}

private struct PortfolioKey: EnvironmentKey {
    static let defaultValue = PortfolioStore.shared
}

/// App 的狀態。所有修改都會自動存到 JSON 檔（見 Persistence）。
@Observable
final class PortfolioStore {
    private(set) var accounts: [Account]
    /// 依日期由舊到新排序
    private(set) var snapshots: [Snapshot]
    /// 沒有手動記錄的日子，開啟 App 時自動存下的估值點。只用於走勢圖與日曆，
    /// 不參與比較、匯出與更新畫面的預設值
    private(set) var autoSnapshots: [Snapshot] = []

    // 設定（會存檔）
    /// 開啟 App 時，今天還沒記錄就自動存一個估值點
    var autoRecord = true { didSet { persist() } }
    var hideAmounts = false { didSet { persist() } }
    /// 台灣慣例：紅漲綠跌
    var redMeansUp = true { didSet { persist() } }
    /// 開啟「更新資產」時自動帶入最新匯率與幣價
    var autoFetchQuotes = true { didSet { persist() } }
    /// 外觀：跟隨系統、淺色或深色
    var appearance: Appearance = .system { didSet { persist(); appearance.apply() } }

    // 介面狀態
    var isUpdating = false
    /// 從歷史紀錄打開「更新資產」：只能修改今天，日期固定不能改
    var isUpdatingTodayOnly = false
    var isAddingAccount = false
    var isExporting = false
    /// 匯出成試算表（CSV）
    var isExportingSheet = false
    var isImporting = false
    /// 讀檔或存檔失敗時顯示給使用者的訊息
    var alertMessage: String?

    @ObservationIgnored private var persistence: Persistence?

    static let shared = PortfolioStore.load()

    /// 只有 Mac 能改資料。iPhone／iPad 是檢視用：只讀 Mac 同步過來的檔案，
    /// 這樣就不會有兩邊同時修改、互相蓋掉的問題
    #if os(macOS)
    static let canEdit = true
    #else
    static let canEdit = false
    #endif
    var canEdit: Bool { Self.canEdit }

    init(accounts: [Account], snapshots: [Snapshot], autoSnapshots: [Snapshot] = []) {
        self.accounts = accounts
        self.snapshots = snapshots.sorted { $0.date < $1.date }
        self.autoSnapshots = autoSnapshots.sorted { $0.date < $1.date }
    }

    // MARK: 存檔

    /// 讀取資料檔；第一次使用時以試算表的三期資料當作初始內容。
    static func load(from persistence: Persistence = .default) -> PortfolioStore {
        guard canEdit else { return loadReadOnly(from: persistence) }
        let store: PortfolioStore
        var message: String?
        do {
            if let data = try persistence.load() {
                store = PortfolioStore(accounts: data.accounts, snapshots: data.snapshots,
                                       autoSnapshots: data.autoSnapshots ?? [])
                store.autoRecord = data.settings.autoRecord
                store.redMeansUp = data.settings.redMeansUp
                store.hideAmounts = data.settings.hideAmounts
                store.autoFetchQuotes = data.settings.autoFetchQuotes
                store.appearance = data.settings.appearance
            } else {
                store = .sample
            }
        } catch {
            let moved = persistence.quarantine()
            store = .sample
            message = "資料檔無法讀取，已改用範例資料。原本的檔案保留在：\n\(moved?.path ?? persistence.fileURL.path)\n\n也可以從「匯入備份」還原 backups 資料夾中的備份。"
        }
        store.persistence = persistence
        store.persist()
        store.alertMessage = message
        return store
    }

    /// iPhone：讀上次同步下來的那一份；還沒同步過就是空的
    private static func loadReadOnly(from persistence: Persistence) -> PortfolioStore {
        let data = (try? persistence.load()) ?? nil
        let store = PortfolioStore(accounts: data?.accounts ?? [], snapshots: data?.snapshots ?? [],
                                   autoSnapshots: data?.autoSnapshots ?? [])
        // 顯示偏好各裝置自己記，第一次沿用 Mac 的設定
        let defaults = UserDefaults.standard
        store.redMeansUp = defaults.object(forKey: "redMeansUp") as? Bool ?? data?.settings.redMeansUp ?? true
        store.hideAmounts = defaults.object(forKey: "hideAmounts") as? Bool ?? false
        store.appearance = defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .system
        store.persistence = persistence
        return store
    }

    /// iPhone：換成剛同步到的資料（nil 表示取消連接，清空）
    func applySynced(_ data: StoredData?) {
        accounts = data?.accounts ?? []
        snapshots = (data?.snapshots ?? []).sorted { $0.date < $1.date }
        autoSnapshots = (data?.autoSnapshots ?? []).sorted { $0.date < $1.date }
        if let data, UserDefaults.standard.object(forKey: "redMeansUp") == nil {
            redMeansUp = data.settings.redMeansUp
        }
        // 持股可能變了，下次重新整理要重抓報價
        liveBaseID = nil
    }

    var dataFileURL: URL? { persistence?.fileURL }

    func copySheetToClipboard() {
        SheetExport.copyToClipboard(self)
        alertMessage = "已複製 \(snapshots.count) 筆紀錄的表格。到 Google 試算表點一格（例如 A1），按 ⌘V 貼上即可。"
    }

    func revealDataFile() {
        #if os(macOS)
        if let url = dataFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        #endif
    }

    private var storedData: StoredData {
        StoredData(accounts: accounts, snapshots: snapshots,
                   autoSnapshots: autoSnapshots.isEmpty ? nil : autoSnapshots,
                   settings: .init(redMeansUp: redMeansUp, hideAmounts: hideAmounts,
                                  autoFetchQuotes: autoFetchQuotes, appearance: appearance,
                                  autoRecord: autoRecord))
    }

    private func persist(backup: Bool = true) {
        guard let persistence else { return }
        guard canEdit else {
            // iPhone 只記顯示偏好，不寫資料檔
            let defaults = UserDefaults.standard
            defaults.set(redMeansUp, forKey: "redMeansUp")
            defaults.set(hideAmounts, forKey: "hideAmounts")
            defaults.set(appearance.rawValue, forKey: "appearance")
            return
        }
        do {
            try persistence.save(storedData, makeBackup: backup)
            publishToPhone()
        } catch {
            alertMessage = "存檔失敗：\(error.localizedDescription)"
        }
    }

    /// 放一份到 iCloud 雲碟給 iPhone 看（設定裡打開才會做）
    func publishToPhone() {
        #if os(macOS)
        let data = storedData
        Task { @MainActor in PhoneSync.shared.publish(data) }
        #endif
    }

    func exportData() throws -> Data {
        try Persistence.encoder.encode(storedData)
    }

    /// 以匯入的資料取代目前全部資料（取代前會先備份）。
    func importData(_ data: Data) throws {
        guard canEdit else { return }
        let imported = try Persistence.decoder.decode(StoredData.self, from: data)
        let saved = persistence
        persistence = nil   // 批次修改，最後只存一次
        accounts = imported.accounts
        snapshots = imported.snapshots.sorted { $0.date < $1.date }
        autoSnapshots = (imported.autoSnapshots ?? []).sorted { $0.date < $1.date }
        autoRecord = imported.settings.autoRecord
        redMeansUp = imported.settings.redMeansUp
        hideAmounts = imported.settings.hideAmounts
        autoFetchQuotes = imported.settings.autoFetchQuotes
        appearance = imported.settings.appearance
        persistence = saved
        persist()
    }

    var latest: Snapshot? { snapshots.last }

    /// 畫走勢圖與日曆用：手動記錄加上自動估值點，依日期排序
    var chartSnapshots: [Snapshot] { (snapshots + autoSnapshots).sorted { $0.date < $1.date } }

    func isAuto(_ s: Snapshot) -> Bool { autoSnapshots.contains { $0.id == s.id } }

    func deleteAuto(_ s: Snapshot) {
        guard canEdit else { return }
        autoSnapshots.removeAll { $0.id == s.id }
        persist(backup: false)
    }

    func clearAutoSnapshots() {
        guard canEdit else { return }
        autoSnapshots = []
        persist()
    }

    /// 今天還沒有手動記錄時，把「最新記錄的餘額 × 現在的報價」存成今天的估值點。
    /// 一天只留一個（之後再開 App 會更新成較新的數字）。報價沒抓齊就不存，避免混入舊的報價。
    private func recordAutoSnapshot() {
        let cal = Calendar.current
        guard canEdit, autoRecord, let live = liveSnapshot, let latest, !cal.isDateInToday(latest.date),
              Quote.allCases.allSatisfy({ liveQuotes[$0] != nil }),
              heldSymbols.allSatisfy({ liveStocks[$0] != nil }) else { return }
        let existing = autoSnapshots.first { cal.isDateInToday($0.date) }
        let snap = Snapshot(id: existing?.id ?? UUID(), date: .now, quotes: live.quotes, amounts: live.amounts,
                            holdings: live.holdings, stockPrices: live.stockPrices)
        autoSnapshots.removeAll { cal.isDateInToday($0.date) }
        autoSnapshots.append(snap)
        autoSnapshots.sort { $0.date < $1.date }
        persist(backup: false)
    }

    func snapshot(before s: Snapshot) -> Snapshot? {
        snapshots.last { $0.date < s.date }
    }

    /// 包含已封存的帳戶，用於計算歷史數字
    func accounts(in category: AssetCategory) -> [Account] {
        accounts.filter { $0.category == category }
    }

    /// 目前使用中的帳戶（更新畫面與帳戶列表）
    var activeAccounts: [Account] { accounts.filter { !$0.isArchived } }

    func activeAccounts(in category: AssetCategory) -> [Account] {
        activeAccounts.filter { $0.category == category }
    }

    var archivedAccounts: [Account] { accounts.filter(\.isArchived) }

    func account(id: UUID) -> Account? { accounts.first { $0.id == id } }

    /// 有幾筆紀錄包含這個帳戶
    func recordCount(of account: Account) -> Int {
        snapshots.filter { $0.amounts[account.id] != nil }.count
    }

    var activeCategories: [AssetCategory] {
        AssetCategory.allCases.filter { !accounts(in: $0).isEmpty }
    }

    var daysSinceLastUpdate: Int? {
        guard let latest else { return nil }
        return Calendar.current.dateComponents([.day], from: latest.date, to: .now).day
    }

    // MARK: 估值

    func rate(_ currency: Currency, in s: Snapshot) -> Double {
        switch currency {
        case .twd: 1
        case .usd: s.quotes[.usdTWD] ?? 0
        case .jpy: s.quotes[.jpyTWD] ?? 0
        case .gbp: s.quotes[.gbpTWD] ?? 0
        }
    }

    /// 帳戶幣別的價值（持有數量會乘上報價）。
    func nativeValue(of account: Account, in s: Snapshot) -> Double? {
        if case .portfolio = account.valuation {
            let positions = s.holdings[account.id] ?? []
            guard s.amounts[account.id] != nil || !positions.isEmpty else { return nil }
            return (s.amounts[account.id] ?? 0) + positionsValue(positions, in: s)
        }
        guard let amount = s.amounts[account.id] else { return nil }
        switch account.valuation {
        case .balance: return amount
        case .holding(let q): return amount * (s.quotes[q] ?? 0)
        case .portfolio: return nil
        }
    }

    /// 持股市值（以帳戶幣別計）
    func positionsValue(_ positions: [Position], in s: Snapshot) -> Double {
        positions.reduce(0) { $0 + $1.shares * (s.stockPrices[$1.symbol] ?? 0) }
    }

    /// 帳戶的價值會不會隨市場變動（股價、幣價或匯率）
    func isMarketLinked(_ account: Account) -> Bool {
        if account.currency != .twd { return true }
        switch account.valuation {
        case .balance: return false
        case .holding, .portfolio: return true
        }
    }

    /// 以台幣計，負債為負值。
    func value(of account: Account, in s: Snapshot) -> Double {
        let v = (nativeValue(of: account, in: s) ?? 0) * rate(account.currency, in: s)
        return account.category.isLiability ? -v : v
    }

    func total(_ category: AssetCategory, in s: Snapshot) -> Double {
        accounts(in: category).reduce(0) { $0 + value(of: $1, in: s) }
    }

    func total(_ currency: Currency, in s: Snapshot) -> Double {
        accounts.filter { $0.currency == currency && !$0.category.isLiability }
            .reduce(0) { $0 + value(of: $1, in: s) }
    }

    func netWorth(_ s: Snapshot) -> Double {
        accounts.reduce(0) { $0 + value(of: $1, in: s) }
    }

    func grossAssets(_ s: Snapshot) -> Double {
        accounts.filter { !$0.category.isLiability }.reduce(0) { $0 + value(of: $1, in: s) }
    }

    // MARK: 變更

    /// 同一天只保留一筆紀錄，再次儲存會覆蓋。
    func save(_ snapshot: Snapshot) {
        guard canEdit else { return }
        snapshots.removeAll { Calendar.current.isDate($0.date, inSameDayAs: snapshot.date) }
        // 同一天有了手動記錄，自動估值點就不需要了
        autoSnapshots.removeAll { Calendar.current.isDate($0.date, inSameDayAs: snapshot.date) }
        snapshots.append(snapshot)
        snapshots.sort { $0.date < $1.date }
        persist()
    }

    func hasSnapshot(on date: Date) -> Bool {
        snapshots.contains { Calendar.current.isDate($0.date, inSameDayAs: date) }
    }

    func delete(_ snapshot: Snapshot) {
        guard canEdit else { return }
        snapshots.removeAll { $0.id == snapshot.id }
        persist()
    }

    func add(_ account: Account) {
        guard canEdit else { return }
        accounts.append(account)
        persist()
    }

    // MARK: 即時估值

    enum LiveStatus: Equatable { case idle, loading, ready, failed }

    private(set) var liveQuotes: [Quote: Double] = [:]
    private(set) var liveStocks: [String: StockQuote] = [:]
    private(set) var liveUpdatedAt: Date?
    private(set) var liveStatus: LiveStatus = .idle
    private(set) var liveErrors: [String] = []

    static let liveSnapshotID = UUID(uuidString: "00000000-0000-0000-0000-00000000117E")!

    /// 最新紀錄的持股與餘額 × 現在的報價
    var liveSnapshot: Snapshot? {
        guard let latest, liveUpdatedAt != nil else { return nil }
        return Snapshot(id: Self.liveSnapshotID, date: liveUpdatedAt ?? .now,
                        quotes: latest.quotes.merging(liveQuotes) { _, new in new },
                        amounts: latest.amounts, holdings: latest.holdings,
                        stockPrices: latest.stockPrices.merging(liveStocks.mapValues(\.price)) { _, new in new })
    }

    /// 最新紀錄裡所有持股的代號
    var heldSymbols: [String] {
        guard let latest else { return [] }
        return Array(Set(latest.holdings.values.flatMap { $0.map(\.symbol) })).sorted()
    }

    var isLiveStale: Bool {
        guard let liveUpdatedAt else { return true }
        return Date.now.timeIntervalSince(liveUpdatedAt) > 300
    }

    /// 即時估值是根據哪一筆紀錄算的
    @ObservationIgnored private(set) var liveBaseID: UUID?

    /// 每次重新整理遞增；只採用最新一次請求的結果
    @ObservationIgnored private var liveRequestID = 0

    @MainActor
    func refreshLive() async {
        guard latest != nil else { return }
        liveRequestID += 1
        let requestID = liveRequestID
        liveStatus = .loading
        async let quotes = QuoteService.fetch(for: .now)
        async let stocks = StockService.quotes(heldSymbols)
        let (q, s) = await (quotes, stocks)
        // 已有更新的請求（例如剛存了新紀錄），這次的結果作廢
        guard requestID == liveRequestID else { return }
        // 被取消的請求不算失敗，保留原本的數字
        if Task.isCancelled {
            liveStatus = liveUpdatedAt == nil ? .idle : .ready
            return
        }
        liveQuotes = q.values
        liveStocks = s.quotes
        liveBaseID = latest?.id
        liveErrors = q.errors + s.errors
        let gotAnything = !q.values.isEmpty || !s.quotes.isEmpty
        if gotAnything { liveUpdatedAt = .now }
        liveStatus = gotAnything ? .ready : .failed
        if gotAnything { recordAutoSnapshot() }
    }

    /// 把「輸入餘額」的股票帳戶改成持股明細。過去的金額會當作帳戶現金保留，歷史不變。
    func convertToPortfolio(_ account: Account) {
        var a = account
        a.valuation = .portfolio
        update(a)
    }

    // MARK: 結帳日與繳費日

    /// 和這個帳戶共用結帳日、繳費日的帳戶（同銀行、都選擇共用的使用中負債帳戶，包含自己）
    func billGroup(for account: Account) -> [Account] {
        guard account.sharesBillDates, let bank = account.bankDomain else { return [account] }
        let members = activeAccounts(in: .liability).filter { $0.sharesBillDates && $0.bankDomain == bank }
        return members.contains { $0.id == account.id } ? members : [account] + members
    }

    /// 一組帳戶共用的日期：成員中最近設定的那一個（日期最晚的）
    func groupBillDate(_ kind: BillEvent.Kind, for account: Account) -> BillDate? {
        billGroup(for: account).compactMap { $0.billDate(kind) }.max { $0.date < $1.date }
    }

    /// from 起 within 天內的結帳日、繳費日；同銀行共用日期的卡合成一筆
    func billEvents(from: Date, within days: Int) -> [BillEvent] {
        var seen = Set<UUID>()
        var out: [BillEvent] = []
        for a in activeAccounts(in: .liability) where !seen.contains(a.id) {
            // 貸款：每月固定扣款
            if a.isLoan {
                seen.insert(a.id)
                out += a.loanEvents(from: from, within: days)
                continue
            }
            let group = billGroup(for: a)
            group.forEach { seen.insert($0.id) }
            // 用整組的日期算，代表帳戶選有設定日期的那一張
            var rep = group.first { $0.dueDate != nil || $0.statementDate != nil } ?? a
            rep.dueDate = groupBillDate(.due, for: a)
            rep.statementDate = groupBillDate(.statement, for: a)
            out += rep.billEvents(from: from, within: days).map { e in
                var e = e
                e.accounts = group
                return e
            }
        }
        return out.sorted { $0.date < $1.date }
    }

    /// 這一期繳費前要處理的事。信用卡：每個有要繳金額的幣別一件（台幣＝預約轉帳、外幣＝換匯），
    /// 同銀行共用日期的卡一起算；貸款：預約轉帳有沒有設定到這一期
    func paymentStatus(for event: BillEvent) -> PaymentStatus? {
        guard event.kind == .due else { return nil }
        let cal = Calendar.current
        let group = event.accounts
        if group.contains(where: { $0.autoDebit == true }) { return .autoDebit }
        if event.account.isLoan {
            let a = event.account
            let until = a.paymentScheduledUntil
            let done = until.map { cal.startOfDay(for: $0) >= event.date } ?? false
            return .tasks([PaymentTask(currency: a.currency, done: done, scheduledUntil: until,
                                       transferTo: a.paymentAccountID.flatMap { account(id: $0)?.name })])
        }
        // 繳費日前還會結帳一次（例如下個月的繳費日）：帳單還沒出來，不能拿這期的金額判斷
        let today = cal.startOfDay(for: .now)
        let ids = Set(group.map(\.id))
        if let days = cal.dateComponents([.day], from: today, to: event.date).day, days > 0,
           let statement = billEvents(from: today, within: days)
               .first(where: { $0.kind == .statement && $0.date < event.date && $0.accounts.contains { ids.contains($0.id) } }) {
            return .notBilled(statement.date)
        }
        // 最近一筆紀錄裡有要繳的卡（0、留空或退款的不用處理）
        let owing = group.filter { (latest?.amounts[$0.id] ?? 0) > 0 }
        if owing.isEmpty { return .nothingDue }
        // 設定的那一期：日期之後若有微調（假日），前後 10 天內都算同一期
        func doneThisPeriod(_ a: Account) -> Bool {
            guard let d = a.paymentScheduledFor else { return false }
            return abs(cal.dateComponents([.day], from: cal.startOfDay(for: d), to: event.date).day ?? 99) <= 10
        }
        let currencies = Currency.allCases.filter { c in owing.contains { $0.currency == c } }
        return .tasks(currencies.map { c in
            PaymentTask(currency: c, done: owing.filter { $0.currency == c }.allSatisfy(doneThisPeriod))
        })
    }

    /// 貸款：預約轉帳設定到哪天、轉入哪個帳戶（until 為 nil 表示沒設定）
    func setLoanTransfer(until: Date?, to transferAccount: UUID?, for accountID: UUID) {
        guard canEdit, let i = accounts.firstIndex(where: { $0.id == accountID }) else { return }
        accounts[i].paymentScheduledUntil = until.map { Calendar.current.startOfDay(for: $0) }
        accounts[i].paymentAccountID = until == nil ? nil : transferAccount
        persist()
    }

    /// 設定自動扣款；同銀行共用日期的卡一起改（同一個扣款帳戶）
    func setAutoDebit(_ on: Bool, for accountID: UUID) {
        guard canEdit, let base = account(id: accountID) else { return }
        for member in billGroup(for: base) {
            guard let i = accounts.firstIndex(where: { $0.id == member.id }) else { continue }
            accounts[i].autoDebit = on ? true : nil
        }
        persist()
    }

    /// 勾選或取消這期的「已設定預約轉帳」（外幣是「已換匯」）；只改那個幣別的卡
    func setPaymentDone(_ on: Bool, currency: Currency, for event: BillEvent) {
        guard canEdit else { return }
        for member in event.accounts where member.currency == currency {
            guard let i = accounts.firstIndex(where: { $0.id == member.id }) else { continue }
            accounts[i].paymentScheduledFor = on ? event.date : nil
        }
        persist()
    }

    /// 確認或修改某一期的結帳日、繳費日（之後的月份會從這天帶入）；同銀行共用日期的卡一起改
    func setBillDate(_ date: Date?, kind: BillEvent.Kind, for accountID: UUID) {
        guard canEdit, let base = account(id: accountID) else { return }
        for member in billGroup(for: base) {
            guard var a = account(id: member.id) else { continue }
            let value = date.map(BillDate.init)
            if kind == .due { a.dueDate = value } else { a.statementDate = value }
            if let i = accounts.firstIndex(where: { $0.id == a.id }) { accounts[i] = a }
        }
        persist()
    }

    func update(_ account: Account) {
        guard canEdit, let i = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[i] = account
        persist()
    }

    func setArchived(_ account: Account, _ archived: Bool) {
        var a = account
        a.isArchived = archived
        update(a)
    }

    /// 永久刪除帳戶，連同所有紀錄中的金額
    func delete(_ account: Account) {
        guard canEdit else { return }
        accounts.removeAll { $0.id == account.id }
        for i in snapshots.indices { snapshots[i].amounts[account.id] = nil }
        IconLoader.removeCustom(accountID: account.id)
        persist()
    }
}
