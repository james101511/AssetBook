import SwiftUI
import UniformTypeIdentifiers

@main
struct AssetBookApp: App {
    @State private var store = PortfolioStore.shared

    #if os(macOS)
    init() {
        // 用 `swift run` 啟動時讓視窗出現在前景；在 Xcode 專案中沒有影響。
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.portfolio, store)
                #if os(iOS)
                .phoneLock()
                .preferredColorScheme(store.appearance.scheme)
                #else
                .onAppear { store.appearance.apply() }
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1120, height: 780)
        .commands {
            CommandGroup(after: .newItem) {
                Button("更新資產…") { store.isUpdating = true }
                    .keyboardShortcut("u", modifiers: .command)
                Button("新增帳戶…") { store.isAddingAccount = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .importExport) {
                Button("匯出備份…") { store.isExporting = true }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("匯入備份…") { store.isImporting = true }
                Divider()
                Button("匯出成試算表 (CSV)…") { store.isExportingSheet = true }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                Button("複製為試算表") { store.copySheetToClipboard() }
                Divider()
                Button("在 Finder 中顯示資料檔") { store.revealDataFile() }
            }
            CommandGroup(after: .toolbar) {
                Toggle("隱藏金額", isOn: $store.hideAmounts)
                    .keyboardShortcut("h", modifiers: [.command, .shift])
            }
        }
        #endif

        #if os(macOS)
        Settings {
            SettingsView()
                .environment(\.portfolio, store)
                .frame(width: 540, height: 640)
        }
        #endif
    }
}

enum AppTab: Hashable {
    case overview, accounts(AccountsFilter), history, settings
}

/// 帳戶頁的分頁：全部（摘要）或單一分類
enum AccountsFilter: String, CaseIterable, Identifiable, Hashable {
    case all, crypto, stocks, cash, liability

    var id: Self { self }

    init(_ category: AssetCategory) { self = AccountsFilter(rawValue: category.rawValue) ?? .all }

    var category: AssetCategory? { AssetCategory(rawValue: rawValue) }

    var shortTitle: String {
        switch self {
        case .all: "全部"
        case .crypto: "加密"
        case .stocks: "股票"
        case .cash: "現金"
        case .liability: "負債"
        }
    }

    var title: String { category?.title ?? "全部帳戶" }
    var symbol: String { category?.symbol ?? "square.grid.2x2.fill" }
}

struct RootView: View {
    @Environment(\.portfolio) private var store
    @State private var tab: AppTab = .overview
    @State private var pendingImport: Data?
    /// iPhone／iPad：帳戶頁目前的分頁（記住上次停留的位置）
    @AppStorage("accountsFilter") private var accountsFilter: AccountsFilter = .all

    var body: some View {
        @Bindable var store = store
        content
        .background { categoryShortcuts }
        // 手機只能看，用不到這些；而且外層掛了 fileImporter，裡面選資料夾的就打不開
        #if os(macOS)
        .sheet(isPresented: $store.isUpdating, onDismiss: { store.isUpdatingTodayOnly = false }) {
            UpdateSheet(base: store.latest, accounts: store.activeAccounts, todayOnly: store.isUpdatingTodayOnly)
                .environment(\.portfolio, store)
        }
        .sheet(isPresented: $store.isAddingAccount) {
            AccountEditor()
                .environment(\.portfolio, store)
        }
        // 備份（JSON）和試算表（CSV）共用同一個匯出：同一個畫面掛兩個 fileExporter 會互相干擾，
        // 掛在背景元件上在 Mac 又不會觸發
        .fileExporter(isPresented: Binding(get: { store.isExporting || store.isExportingSheet },
                                           set: { if !$0 { store.isExporting = false; store.isExportingSheet = false } }),
                      document: exportDocument,
                      contentType: store.isExportingSheet ? .commaSeparatedText : .json,
                      defaultFilename: store.isExportingSheet ? SheetExport.defaultFilename : "AssetBook-\(Fmt.day(.now))") { result in
            if case .failure(let error) = result { store.alertMessage = "匯出失敗：\(error.localizedDescription)" }
        }
        .fileImporter(isPresented: $store.isImporting, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                pendingImport = try Data(contentsOf: url)
            } catch {
                store.alertMessage = "無法讀取檔案：\(error.localizedDescription)"
            }
        }
        .confirmationDialog("以匯入的檔案取代目前所有資料？",
                            isPresented: .init(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                            titleVisibility: .visible) {
            Button("取代", role: .destructive) {
                guard let data = pendingImport else { return }
                do { try store.importData(data) } catch {
                    store.alertMessage = "這個檔案不是有效的 AssetBook 備份：\(error.localizedDescription)"
                }
                pendingImport = nil
            }
        } message: {
            Text("目前的資料會先自動備份到 backups 資料夾。")
        }
        #endif
        .alert("AssetBook", isPresented: .init(get: { store.alertMessage != nil }, set: { if !$0 { store.alertMessage = nil } })) {
            Button("好") { store.alertMessage = nil }
        } message: {
            Text(store.alertMessage ?? "")
        }
    }

    #if os(macOS)
    private var content: some View { navigation }

    /// Mac：原生雙欄側邊欄，右側依選取整個換成對應的頁面。
    /// 不用 TabView 的 sidebarAdaptable：它在分頁之間共用底層列表，
    /// 各分頁的列表結構不同時，切換幾次就會卡住。
    private var navigation: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 2) {
                    SidebarRow(title: "總覽", symbol: "chart.pie", selected: tab == .overview) { tab = .overview }
                    SidebarRow(title: "歷史紀錄", symbol: "clock.arrow.circlepath", selected: tab == .history) { tab = .history }
                }
                Text("帳戶")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 24).padding(.bottom, 8)
                VStack(spacing: 2) {
                    ForEach(AccountsFilter.allCases) { f in
                        SidebarRow(title: f.title, symbol: f.symbol, selected: tab == .accounts(f)) { tab = .accounts(f) }
                    }
                }
                Spacer(minLength: 16)
                SidebarRow(title: "設定", symbol: "gearshape", selected: tab == .settings) { tab = .settings }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color.sidebarBackground)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            NavigationStack { detail(for: tab) }
                .id(tab)
                .environment(\.portfolio, store)
        }
    }

    @ViewBuilder private func detail(for tab: AppTab) -> some View {
        switch tab {
        case .overview: DashboardView(tab: $tab)
        case .accounts(let f): AccountsView(filter: sidebarFilter(f), showsPicker: false)
        case .history: HistoryView()
        case .settings: SettingsView()
        }
    }
    #else
    @Environment(\.scenePhase) private var scenePhase
    @State private var accountsPath = NavigationPath()
    private var sync: PhoneSync { .shared }

    @ViewBuilder private var content: some View {
        Group {
            if sync.isLinked || !store.snapshots.isEmpty { navigation } else { ConnectView() }
        }
        // 打開 App、從背景回來時讀一次，開著的時候每分鐘再看一次有沒有新的
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await sync.refresh(store: store)
                // 剛換成新的資料：持股可能不一樣，重抓一次報價
                if store.liveUpdatedAt != nil, store.liveBaseID == nil { await store.refreshLive() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// 底部只有一個「帳戶」分頁：要去某個分類時，切到帳戶頁並選好上面的分類
    private var phoneTab: Binding<AppTab> {
        Binding(get: { tab }, set: { new in
            if case .accounts(let f) = new {
                accountsFilter = f
                accountsPath = NavigationPath()   // 停在某個帳戶的明細時，先回到分類頁
                tab = .accounts(.all)
            } else {
                tab = new
            }
        })
    }

    /// iPhone：底部分頁；iPad：可收合的側邊欄
    private var navigation: some View {
        TabView(selection: $tab) {
            Tab("總覽", systemImage: "chart.pie.fill", value: .overview) {
                NavigationStack { DashboardView(tab: phoneTab) }
                    .environment(\.portfolio, store)
            }
            Tab("帳戶", systemImage: "building.columns.fill", value: .accounts(.all)) {
                NavigationStack(path: $accountsPath) { AccountsView(filter: $accountsFilter) }
                    .environment(\.portfolio, store)
            }
            Tab("歷史紀錄", systemImage: "clock.arrow.circlepath", value: .history) {
                NavigationStack { HistoryView() }
                    .environment(\.portfolio, store)
            }
            Tab("設定", systemImage: "gearshape", value: .settings) {
                NavigationStack { PhoneSettingsView() }
                    .environment(\.portfolio, store)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // 字級跟著系統放大，但到一個上限，數字才不會被切掉
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
    #endif

    private var exportDocument: ExportDocument? {
        if store.isExportingSheet { return ExportDocument(data: SheetExport.csvData(store)) }
        if store.isExporting { return (try? store.exportData()).map(ExportDocument.init) }
        return nil
    }

    /// Mac 側邊欄：每個分頁固定顯示自己的分類（不能跟著目前選取變動，否則切換時
    /// 正要離開的分頁也會重畫，側邊欄會發生重入而卡住）；「全部」裡點分類卡片才切換側邊欄。
    private func sidebarFilter(_ f: AccountsFilter) -> Binding<AccountsFilter> {
        Binding(get: { f }, set: { tab = .accounts($0) })
    }

    /// ⌘1–⌘5：全部、加密貨幣、股票、現金、負債
    private var categoryShortcuts: some View {
        ForEach(Array(AccountsFilter.allCases.enumerated()), id: \.element) { i, f in
            Button(f.title) {
                withAnimation(.snappy) {
                    #if os(macOS)
                    tab = .accounts(f)
                    #else
                    accountsFilter = f
                    tab = .accounts(.all)
                    #endif
                }
            }
            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
}

/// 側邊欄的一列：選取時是淡淡的亮面加細線，滑過時只亮一點
private struct SidebarRow: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .frame(width: 20)
                    .foregroundStyle(selected ? .primary : .secondary)
                Text(title)
                    .font(.system(size: 14, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(selected ? 0.08 : hovering ? 0.04 : 0))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(selected ? 0.10 : 0), lineWidth: 1)
                    }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: selected)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct SettingsView: View {
    @Environment(\.portfolio) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                LabeledContent {
                    Picker("漲跌顏色", selection: $store.redMeansUp) {
                        Text("紅漲綠跌").tag(true)
                        Text("綠漲紅跌").tag(false)
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    SettingsRow("漲跌顏色", "paintpalette.fill", .pink,
                                detail: store.redMeansUp ? "台灣習慣：上漲為紅色" : "歐美習慣：上漲為綠色")
                }
                LabeledContent {
                    Picker("外觀", selection: $store.appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    SettingsRow("外觀", "circle.lefthalf.filled", .indigo,
                                detail: store.appearance == .system ? "跟隨系統的淺色／深色設定" : "固定使用\(store.appearance.title)")
                }
                Toggle(isOn: $store.hideAmounts) {
                    SettingsRow("隱藏金額", "eye.slash.fill", .gray, detail: "在公共場合或分享螢幕時使用（⇧⌘H）")
                }
            } header: {
                Text("顯示")
            }

            Section {
                Toggle(isOn: $store.autoFetchQuotes) {
                    SettingsRow("自動帶入最新報價", "antenna.radiowaves.left.and.right", .green,
                                detail: "開啟「更新資產」時自動填入匯率、幣價與股價")
                }
                Toggle(isOn: $store.autoRecord) {
                    SettingsRow("沒記錄的日子自動估算", "calendar.badge.clock", .orange,
                                detail: "當天沒記錄時，開啟 App 會用當天行情估一個數字")
                }
                if !store.autoSnapshots.isEmpty {
                    LabeledContent {
                        Button("清除", role: .destructive) { store.clearAutoSnapshots() }
                    } label: {
                        SettingsRow("估算的日子", "trash", .gray, detail: "目前有 \(store.autoSnapshots.count) 天，只用於走勢圖與日曆")
                    }
                }
            } header: {
                Text("報價")
            } footer: {
                Text("\(Image(systemName: "chart.line.uptrend.xyaxis")) 估算：沒記錄的日子，餘額沿用最近一次記錄，股價和匯率用當天的。只出現在走勢圖和歷史紀錄，不影響紀錄、比較與匯出；那天記錄後就會取代它。\n匯率、幣價與股價：Yahoo Finance，無法連線時改用 ExchangeRate-API、CoinGecko、證交所、CNBC。只會下載報價，不會送出任何個人資料。")
            }

            #if os(macOS)
            PhoneSyncSection(store: store)
            #endif

            Section {
                LabeledContent {
                    Button("複製") { store.copySheetToClipboard() }
                } label: {
                    SettingsRow("複製為試算表", "doc.on.clipboard.fill", .blue, detail: "到 Google 試算表點 A1 直接貼上")
                }
                LabeledContent {
                    Button("匯出…") { store.isExportingSheet = true }
                } label: {
                    SettingsRow("匯出 CSV 檔", "tablecells.fill", .green, detail: "Google 試算表「檔案 › 匯入」（⌥⌘E）")
                }
            } header: {
                Text("匯出成試算表")
            }

            Section {
                LabeledContent {
                    Button("匯出…") { store.isExporting = true }
                } label: {
                    SettingsRow("匯出備份", "square.and.arrow.up.fill", .indigo, detail: "完整資料（JSON），可搬到別台電腦")
                }
                LabeledContent {
                    Button("匯入…") { store.isImporting = true }
                } label: {
                    SettingsRow("匯入備份", "square.and.arrow.down.fill", .orange, detail: "會取代目前資料，取代前會先自動備份")
                }
                #if os(macOS)
                LabeledContent {
                    Button("顯示") { store.revealDataFile() }
                } label: {
                    SettingsRow("在 Finder 中顯示資料檔", "folder.fill", .cyan, detail: "~/Library/Application Support/AssetBook")
                }
                #endif
            } header: {
                Text("備份與資料")
            } footer: {
                Text("目前有 \(store.snapshots.count) 筆紀錄、\(store.accounts.count) 個帳戶。所有變更會自動存檔，並在 backups 資料夾保留最近 30 個版本。")
            }

            Section {
                LabeledContent {
                    Button("重新下載") { IconLoader.shared.clearDownloaded() }
                } label: {
                    SettingsRow("帳戶圖示", "photo.on.rectangle.angled", .purple, detail: "銀行或交易所換了 logo 時使用；自訂圖片會保留")
                }
            } header: {
                Text("圖示")
            }

            Section {
                LabeledContent {
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "開發版")
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRow("AssetBook 資產簿", "chart.pie.fill", .accentColor, detail: "版本")
                }
            } header: {
                Text("關於")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("設定")
    }
}

/// 設定列：彩色小圖示＋標題＋說明，仿「系統設定」
struct SettingsRow: View {
    let title: String
    let symbol: String
    let color: Color
    var detail: String?

    init(_ title: String, _ symbol: String, _ color: Color, detail: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.detail = detail
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
