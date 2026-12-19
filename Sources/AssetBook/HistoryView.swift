import SwiftUI

struct HistoryView: View {
    @Environment(\.portfolio) private var store
    @State private var pendingDelete: Snapshot?
    @State private var mode: Mode = .calendar
    /// 目前顯示的月份（該月 1 號）
    @State private var month: Date = Calendar.current.dateInterval(of: .month, for: .now)?.start ?? .now

    enum Mode: String, CaseIterable, Identifiable {
        case calendar = "日曆", list = "列表"
        var id: Self { self }
    }

    var body: some View {
        Group {
            switch mode {
            case .calendar: calendarView
            case .list: listView
            }
        }
        .navigationTitle("歷史紀錄")
        .compactTitle()
        #if os(iOS)
        // 和帳戶頁一樣，切換的選項固定在最上面
        .safeAreaInset(edge: .top, spacing: 0) {
            modePicker
                .labelsHidden()
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.groupedBackground)
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(for: Snapshot.self) { SnapshotDetailView(snapshot: $0) }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                #if os(macOS)
                modePicker.fixedSize()
                #else
                PrivacyToolbarButton(store: store)
                #endif
                if store.canEdit { Menu {
                    Button("複製為試算表", systemImage: "doc.on.clipboard") { store.copySheetToClipboard() }
                    Button("匯出 CSV 檔…", systemImage: "square.and.arrow.down") { store.isExportingSheet = true }
                } label: {
                    Label("匯出成試算表", systemImage: "tablecells")
                }
                .help("匯出所有紀錄，可貼到 Google 試算表") }
                UpdateToolbarButton(store: store)
            }
        }
        .onAppear {
            // 第一次打開時，跳到最新紀錄所在的月份
            if let last = store.snapshots.last?.date,
               let start = Calendar.current.dateInterval(of: .month, for: last)?.start { month = start }
        }
        .confirmationDialog("刪除這筆紀錄？", isPresented: .init(get: { pendingDelete != nil },
                                                          set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { s in
            Button("刪除 \(s.date.formatted(.dateTime.month(.defaultDigits).day())) 的紀錄", role: .destructive) {
                withAnimation { store.delete(s) }
            }
        } message: { _ in
            Text("這個動作無法復原。")
        }
    }

    private var modePicker: some View {
        Picker("檢視", selection: $mode) {
            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    // MARK: 日曆

    private var calendarView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    monthHeader
                    weekdayRow
                    dayGrid
                }
                #if os(iOS)
                // 左右滑換月
                .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { g in
                    let x = g.translation.width
                    if abs(x) > 60, abs(x) > abs(g.translation.height) * 2 { shiftMonth(x < 0 ? 1 : -1) }
                })
                .sensoryFeedback(.selection, trigger: month)
                #endif
                monthSummary
                #if os(iOS)
                monthBills
                #endif
            }
            .padding()
            #if os(iOS)
            .padding(.top, -8)
            #endif
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .background(Color.groupedBackground)
    }

    private var cal: Calendar { .current }

    private func shiftMonth(_ delta: Int) {
        if let d = cal.date(byAdding: .month, value: delta, to: month) {
            withAnimation(.easeOut(duration: 0.2)) { month = d }
        }
    }

    private var monthHeader: some View {
        HStack(spacing: 12) {
            Text(month.formatted(.dateTime.year().month(.wide)))
                .font(.title3.weight(.medium))
            Spacer()
            Button("今天") {
                if let start = cal.dateInterval(of: .month, for: .now)?.start {
                    withAnimation(.easeOut(duration: 0.2)) { month = start }
                }
            }
            .buttonStyle(.plain)
            .font(.subheadline)
            .foregroundStyle(.soft)
            Button { shiftMonth(-1) } label: { monthArrow("chevron.left") }
                .buttonStyle(.plain)
                .help("上個月")
            Button { shiftMonth(1) } label: { monthArrow("chevron.right") }
                .buttonStyle(.plain)
                .help("下個月")
        }
        .foregroundStyle(.primary)
    }

    private func monthArrow(_ symbol: String) -> some View {
        Image(systemName: symbol)
            #if os(iOS)
            .font(.body.weight(.medium))
            .frame(width: 40, height: 40)
            .contentShape(Rectangle())
            #endif
            .accessibilityLabel(symbol == "chevron.left" ? "上個月" : "下個月")
    }

    #if os(iOS)
    /// 這個月的繳費與結帳：日曆格子放不下卡名，列在下面
    @ViewBuilder private var monthBills: some View {
        let days = cal.range(of: .day, in: .month, for: month)?.count ?? 31
        let bills = store.billEvents(from: month, within: days - 1)
        if !bills.isEmpty {
            Card {
                Text("本月繳費與結帳").font(.headline.weight(.medium))
                VStack(spacing: 12) {
                    ForEach(bills) { b in
                        HStack(spacing: 12) {
                            Text(b.date.formatted(.dateTime.month(.defaultDigits).day()))
                                .monospacedDigit().foregroundStyle(.soft)
                                .frame(width: 48, alignment: .leading)
                            Text(b.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(b.kind == .due ? "繳費" : "結帳")
                                .foregroundStyle(b.kind == .due ? Color.textRed : Color.softInk)
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
    }
    #endif

    private var weekdayRow: some View {
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let first = cal.firstWeekday - 1
        return HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { i in
                Text(symbols[(first + i) % 7])
                    .font(.note).monospacedDigit()
                    .foregroundStyle(.soft)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// 這個月的每一格：前面補空白，讓 1 號對到正確的星期
    private var dayCells: [Date?] {
        guard let interval = cal.dateInterval(of: .month, for: month),
              let count = cal.range(of: .day, in: .month, for: month)?.count else { return [] }
        let lead = (cal.component(.weekday, from: interval.start) - cal.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: lead)
        for d in 0..<count { cells.append(cal.date(byAdding: .day, value: d, to: interval.start)) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }

    private var dayGrid: some View {
        // 同一天有手動記錄就用手動的，否則用自動估值點
        let byDay = Dictionary((store.autoSnapshots + store.snapshots).map { (cal.startOfDay(for: $0.date), $0) },
                               uniquingKeysWith: { _, manual in manual })
        let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        // 這個月每一天的結帳日、繳費日
        let monthLength = cal.range(of: .day, in: .month, for: month)?.count ?? 31
        let bills = Dictionary(grouping: store.billEvents(from: month, within: monthLength - 1)) { cal.startOfDay(for: $0.date) }
        return LazyVGrid(columns: cols, spacing: 6) {
            ForEach(Array(dayCells.enumerated()), id: \.offset) { _, day in
                if let day {
                    if let snap = byDay[cal.startOfDay(for: day)] {
                        let auto = store.isAuto(snap)
                        NavigationLink(value: snap) {
                            DayCell(day: day, snapshot: snap, previous: store.snapshot(before: snap), isAuto: auto,
                                    bills: bills[cal.startOfDay(for: day)] ?? [])
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if store.canEdit {
                                if auto {
                                    Button("刪除估算", systemImage: "trash", role: .destructive) { store.deleteAuto(snap) }
                                } else {
                                    Button("刪除紀錄", systemImage: "trash", role: .destructive) { pendingDelete = snap }
                                }
                            }
                        }
                    } else {
                        DayCell(day: day, snapshot: nil, previous: nil, bills: bills[cal.startOfDay(for: day)] ?? [])
                    }
                } else {
                    Color.clear.frame(height: DayCell.height)
                }
            }
        }
    }

    /// 這個月的紀錄數與淨資產變化（和上個月最後一筆比）
    @ViewBuilder private var monthSummary: some View {
        let inMonth = store.snapshots.filter { cal.isDate($0.date, equalTo: month, toGranularity: .month) }
        if let last = inMonth.last {
            let baseline = store.snapshots.last { $0.date < (inMonth.first?.date ?? last.date) } ?? inMonth.first!
            let delta = store.netWorth(last) - store.netWorth(baseline)
            let autoCount = store.autoSnapshots.filter { cal.isDate($0.date, equalTo: month, toGranularity: .month) }.count
            #if os(iOS)
            AdaptiveRow {
                Text("本月 \(inMonth.count) 筆紀錄" + (autoCount > 0 ? "、\(autoCount) 天估算" : ""))
            } trailing: {
                if baseline.id != last.id {
                    DeltaText(delta: delta)
                    Text("較 \(baseline.date.formatted(.dateTime.month(.defaultDigits).day()))")
                }
            }
            .font(.note).monospacedDigit().foregroundStyle(.soft)
            .padding(.horizontal, 4)
            #else
            HStack(spacing: 8) {
                Text("本月 \(inMonth.count) 筆紀錄" + (autoCount > 0 ? "、\(autoCount) 天估算" : ""))
                if baseline.id != last.id {
                    Text("·")
                    DeltaText(delta: delta)
                    Text("vs \(baseline.date.formatted(.dateTime.month(.defaultDigits).day()))")
                }
            }
            .font(.note).monospacedDigit().foregroundStyle(.soft)
            .padding(.horizontal, 4)
            #endif
            #if os(iOS)
            Text("單位：萬元。有底色的是紀錄，其他是估算。")
                .font(.note).foregroundStyle(.soft)
                .padding(.horizontal, 4)
                .padding(.top, -10)
            #endif
        } else {
            Text("這個月沒有紀錄")
                .font(.note).monospacedDigit().foregroundStyle(.soft)
                .padding(.horizontal, 4)
        }
    }

    // MARK: 列表

    #if os(iOS)
    private struct MonthGroup: Identifiable {
        let id: Date
        var items: [Snapshot]
    }

    /// 由新到舊，依月份分組
    private var monthGroups: [MonthGroup] {
        var groups: [MonthGroup] = []
        for s in store.chartSnapshots.reversed() {
            let m = cal.dateInterval(of: .month, for: s.date)?.start ?? s.date
            if groups.last?.id == m { groups[groups.count - 1].items.append(s) } else { groups.append(.init(id: m, items: [s])) }
        }
        return groups
    }

    /// 手機：依月份分段，年份只在段落標題出現；來源直接寫「紀錄」「估算」
    private var listView: some View {
        List {
            ForEach(monthGroups) { g in
                Section {
                    ForEach(g.items) { s in
                        let auto = store.isAuto(s)
                        NavigationLink(value: s) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(s.date.formatted(.dateTime.month(.defaultDigits).day())) \(s.date.formatted(.dateTime.weekday(.abbreviated)))")
                                    Text(auto ? "估算" : "紀錄").font(.note).foregroundStyle(.soft)
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 3) {
                                    let net = store.netWorth(s)
                                    MoneyText(value: net).fontWeight(auto ? .regular : .semibold)
                                    if let prev = store.snapshot(before: s) {
                                        let old = store.netWorth(prev)
                                        DeltaText(delta: net - old, base: old).font(.note)
                                    }
                                }
                                .lineLimit(1)
                                .fixedSize()
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    Text(g.id.formatted(.dateTime.year().month(.wide))).foregroundStyle(.soft)
                }
            }
        }
        .phoneList()
    }
    #else
    private var listView: some View {
        List {
            // 手動紀錄和自動估值點一起列出，日期下方用筆／走勢線圖示分開
            ForEach(store.chartSnapshots.reversed()) { s in
                let auto = store.isAuto(s)
                NavigationLink(value: s) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.date.formatted(.dateTime.year().month().day()))
                                .font(.body.weight(.medium))
                            // 日期下方標出這天的來源：筆＝手動記錄，走勢線＝App 用當天行情估的
                            (Text(s.date.formatted(.relative(presentation: .named))) + Text(" · ")
                                + Text(Image(systemName: auto ? "chart.line.uptrend.xyaxis" : "pencil")))
                                .font(.note).foregroundStyle(.soft)
                                .help(auto ? "估算：餘額沿用最近一次記錄，行情用當天的" : "手動記錄")
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            let net = store.netWorth(s)
                            MoneyText(value: net)
                                .font(.body.weight(.medium))
                                .foregroundStyle(auto ? Color.estimateInk : Color.primary)
                            if let prev = store.snapshot(before: s) {
                                let old = store.netWorth(prev)
                                DeltaText(delta: net - old, base: old).font(.note)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .swipeActions {
                    if store.canEdit {
                        if auto {
                            Button("刪除估算", systemImage: "trash", role: .destructive) { store.deleteAuto(s) }
                        } else {
                            Button("刪除", systemImage: "trash", role: .destructive) { pendingDelete = s }
                        }
                    }
                }
                .contextMenu {
                    if store.canEdit {
                        if auto {
                            Button("刪除估算", systemImage: "trash", role: .destructive) { store.deleteAuto(s) }
                        } else {
                            Button("刪除紀錄", systemImage: "trash", role: .destructive) { pendingDelete = s }
                        }
                    }
                }
            }
        }
    }
    #endif
}

/// 日曆裡的一天：有紀錄就顯示淨資產與變動，點下去看那天的明細
private struct DayCell: View {
    @Environment(\.portfolio) private var store
    let day: Date
    let snapshot: Snapshot?
    let previous: Snapshot?
    /// 估算（自動估值點）：數字前加走勢線圖示、格子不上底色
    var isAuto = false
    /// 這天的結帳日、繳費日
    var bills: [BillEvent] = []

    // 手機的格子很窄：省掉圖示，留空間給數字（估算的日子仍然是灰字、沒有底色）
    #if os(iOS)
    static let height: CGFloat = 68
    private static let padding: CGFloat = 3
    /// 單位固定是萬（下方有說明），格子裡就不用每格寫一次
    private static func amount(_ v: Double) -> String { (v / 10_000).formatted(.number.precision(.fractionLength(0))) }
    private static func change(_ d: Double) -> String {
        let w = (d / 10_000).rounded()
        return w == 0 ? "0" : (w > 0 ? "+" : "−") + abs(w).formatted(.number.precision(.fractionLength(0)))
    }
    private static let amountFont = Font.system(size: 13, weight: .semibold).monospacedDigit()
    private static let deltaFont = Font.system(size: 11, weight: .medium)
    private var sourceIcon: Text { Text("") }
    #else
    static let height: CGFloat = 76
    private static let padding: CGFloat = 8
    private static func amount(_ v: Double) -> String { Fmt.wan(v) }
    private static func change(_ d: Double) -> String { (d > 0 ? "+" : "") + Fmt.wan(d) }
    private static let amountFont = Font.system(size: 12).monospacedDigit()
    private static let deltaFont = Font.system(size: 10)
    private var sourceIcon: Text {
        Text("\(Image(systemName: isAuto ? "chart.line.uptrend.xyaxis" : "pencil")) ").foregroundColor(.softInk)
    }
    #endif

    var body: some View {
        let isToday = Calendar.current.isDateInToday(day)
        VStack(alignment: .leading, spacing: 4) {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.note.weight(isToday ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isToday ? Color.white : (snapshot == nil ? Color.softInk : Color.primary))
                .frame(minWidth: 20, minHeight: 20)
                .background(isToday ? Color.accentColor : .clear, in: Circle())
            if let snapshot {
                let net = store.netWorth(snapshot)
                Spacer(minLength: 0)
                // 跟列表一樣：手動記錄前面加筆，App 自己估的加走勢線
                (sourceIcon + Text(store.hideAmounts ? "••" : Self.amount(net)))
                    .font(Self.amountFont)
                    .foregroundStyle(isAuto ? Color.estimateInk : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let previous {
                    let d = net - store.netWorth(previous)
                    Text(store.hideAmounts ? (d > 0 ? "▲" : d < 0 ? "▼" : "—")
                                           : Self.change(d))
                        .font(Self.deltaFont).monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(store.deltaColor(Self.change(d) == "0" ? 0 : d))
                }
            }
            if !bills.isEmpty {
                #if os(iOS)
                // 手機只標出這天有繳費或結帳，卡名列在日曆下面
                if snapshot == nil { Spacer(minLength: 0) }
                Text(bills.contains { $0.kind == .due } ? "繳費" : "結帳")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(bills.contains { $0.kind == .due } ? Color.textRed : Color.softInk)
                #else
                Spacer(minLength: 0)
                ForEach(bills.prefix(2)) { b in
                    // 從上個月帶入、還沒確認的日子加「?」
                    Text("\(b.shortTitle) \(b.name)\(b.needsConfirm ? "?" : "")")
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .foregroundStyle(b.kind == .due ? Color.textRed : Color.softInk)
                        .opacity(b.needsConfirm ? 0.6 : 1)
                }
                if bills.count > 2 {
                    Text("+\(bills.count - 2)").font(.system(size: 10)).foregroundStyle(.soft)
                }
                #endif
            }
        }
        .padding(Self.padding)
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .topLeading)
        .background(snapshot == nil || isAuto ? Color.clear : Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct SnapshotDetailView: View {
    @Environment(\.portfolio) private var store
    /// 點進來時的那筆紀錄；畫面上顯示的是這一天在 store 裡最新的版本（修改後會馬上更新）
    let snapshot: Snapshot
    @State private var notTodayAlert = false
    /// 點了今天紀錄中的某個帳戶：只改這一項
    @State private var editingAccount: Account?

    /// 同一天的最新紀錄：手動記錄優先，其次自動估值點，都找不到才用點進來時的資料
    private var current: Snapshot {
        let cal = Calendar.current
        return store.snapshots.last { cal.isDate($0.date, inSameDayAs: snapshot.date) }
            ?? store.autoSnapshots.last { cal.isDate($0.date, inSameDayAs: snapshot.date) }
            ?? snapshot
    }

    /// 判斷「今天」用的時間：打開畫面、按下修改、跨過午夜時都會更新
    @State private var now = Date.now
    @State private var dayEndedAlert = false

    /// 只能修改今天的紀錄；過了那天就變成唯讀
    private var isToday: Bool { store.canEdit && Calendar.current.isDate(snapshot.date, inSameDayAs: now) }

    var body: some View {
        let snapshot = current
        let prev = store.snapshot(before: snapshot)
        List {
            if store.canEdit || store.isAuto(snapshot) {
                Section {
                    if store.isAuto(snapshot) { estimateNotice(snapshot) }
                    if store.canEdit { editNotice }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    let auto = store.isAuto(snapshot)
                    Text(auto ? "淨資產 · 估算" : "淨資產 · 紀錄").font(.subheadline).foregroundStyle(.soft)
                    // 跟總覽一樣：數字前面標出來源，筆＝手動記錄，走勢線＝用行情估的
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        #if os(macOS)
                        Image(systemName: auto ? "chart.line.uptrend.xyaxis" : "pencil")
                            .font(.system(size: 20)).foregroundStyle(.soft)
                        #endif
                        MoneyText(value: store.netWorth(snapshot))
                            .foregroundStyle(auto ? Color.estimateInk : Color.primary)
                    }
                    .font(.figure(34))
                    if let prev {
                        let old = store.netWorth(prev)
                        HStack(spacing: 8) {
                            DeltaBadge(delta: store.netWorth(snapshot) - old, base: old)
                            #if os(iOS)
                            Text("較 \(prev.date.formatted(.dateTime.month(.defaultDigits).day()))")
                                .font(.subheadline).foregroundStyle(.soft)
                            #endif
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            #if os(macOS)
            quotesSection(snapshot, prev)
            #endif

            ForEach(store.activeCategories) { cat in
                Section {
                    ForEach(store.accounts(in: cat).filter { snapshot.amounts[$0.id] != nil || prev?.amounts[$0.id] != nil }) { a in
                        if isToday {
                            Button { edit(a) } label: {
                                AccountRow(account: a, snapshot: snapshot, previous: prev)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(a.isPortfolio ? "修改持股（打開更新資產）" : "修改這一項")
                        } else {
                            AccountRow(account: a, snapshot: snapshot, previous: prev)
                        }
                    }
                } header: {
                    HStack {
                        Text(cat.title)
                        Spacer()
                        if cat.isLiability {
                            OwedAmount(owed: -store.total(cat, in: snapshot))
                        } else {
                            MoneyText(value: store.total(cat, in: snapshot))
                        }
                    }
                    #if os(iOS)
                    .font(.subheadline.weight(.medium)).foregroundStyle(.soft)
                    #endif
                }
            }
            #if os(iOS)
            // 手機先看自己的帳戶，報價放最後
            quotesSection(snapshot, prev)
            #endif
        }
        .phoneList()
        .compactTitle()
        .navigationTitle(snapshot.date.formatted(.dateTime.year().month().day()))
        .toolbar {
            if store.canEdit {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        openUpdateSheet()
                    } label: {
                        if isToday {
                            Label("修改", systemImage: "square.and.pencil")
                        } else {
                            Label("已鎖定", systemImage: "lock")
                        }
                    }
                    .disabled(!isToday)
                    .help(isToday ? "修改今天的紀錄（⌘U）" : "過去的紀錄，只能查看")
                }
            }
        }
        .sheet(item: $editingAccount) { a in
            AmountEditor(account: a, target: current).environment(\.portfolio, store)
        }
        .onAppear { now = .now }
        // 畫面開著跨過午夜：這一頁馬上變成唯讀，正在修改的視窗也關掉，避免存到已經過去的那一天
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            let wasToday = isToday
            now = .now
            guard wasToday, !isToday else { return }
            let editing = editingAccount != nil || (store.isUpdating && store.isUpdatingTodayOnly)
            editingAccount = nil
            if store.isUpdatingTodayOnly { store.isUpdating = false }
            if editing { dayEndedAlert = true }
        }
        .alert("這一天已經結束", isPresented: $dayEndedAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("已過午夜，這筆變成過去的紀錄，修改沒有儲存。要記錄今天的數字，請從總覽按「更新資產」。")
        }
        .alert("只能修改今天的紀錄", isPresented: $notTodayAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("這筆是 \(snapshot.date.formatted(.dateTime.month().day())) 的紀錄，過去的紀錄不能修改。")
        }
    }

    private func quotesSection(_ snapshot: Snapshot, _ prev: Snapshot?) -> some View {
        Section {
            ForEach(Quote.allCases.filter { (snapshot.quotes[$0] ?? 0) != 0 }) { q in
                QuoteRow(quote: q, value: snapshot.quotes[q] ?? 0, previous: prev?.quotes[q])
            }
        } header: {
            #if os(iOS)
            Text("報價").font(.subheadline.weight(.medium)).foregroundStyle(.soft)
            #else
            Text("報價")
            #endif
        }
    }

    /// 這天沒有記錄、是 App 估的：說明餘額沿用哪一天
    private func estimateNotice(_ s: Snapshot) -> some View {
        let base = store.snapshots.last { $0.date < s.date }
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("估算 · 這天沒有記錄")
                Text(base.map { "餘額沿用 \($0.date.formatted(.dateTime.month(.defaultDigits).day()))，股價和匯率用當天的。" }
                     ?? "股價和匯率用當天的。")
                    .font(.note).foregroundStyle(.soft)
            }
        } icon: {
            Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(.soft)
        }
    }

    /// 頁面最上方的提示：今天可以修改；過去的紀錄只能查看
    @ViewBuilder private var editNotice: some View {
        if isToday {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("今天的紀錄")
                    Text("點任一項目可以直接修改，過了今天就會鎖定。")
                        .font(.note).foregroundStyle(.soft)
                }
            } icon: {
                Image(systemName: "square.and.pencil").foregroundStyle(Color.accentColor)
            }
        } else {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("過去的紀錄")
                    Text("只能查看，不能修改。只有當天的紀錄可以修改。")
                        .font(.note).foregroundStyle(.soft)
                }
            } icon: {
                Image(systemName: "lock.fill").foregroundStyle(.soft)
            }
        }
    }

    private func openUpdateSheet() {
        now = .now
        guard isToday else { notTodayAlert = true; return }
        store.isUpdatingTodayOnly = true
        store.isUpdating = true
    }

    /// 點單一項目：一般帳戶只改這一項的金額；持股帳戶要改股數，改用完整的更新畫面
    private func edit(_ account: Account) {
        now = .now
        guard isToday else { notTodayAlert = true; return }
        if account.isPortfolio { openUpdateSheet() } else { editingAccount = account }
    }
}

/// 歷史明細裡的一列報價：灰色圖示、名稱下方標單位，數字依報價取合適的小數位數，
/// 漲跌欄固定寬度（沒有上一筆就顯示「—」），整欄數字才會對齊
private struct QuoteRow: View {
    @Environment(\.portfolio) private var store
    let quote: Quote
    let value: Double
    let previous: Double?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: quote.symbol)
                .font(.title3)
                .foregroundStyle(.soft)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(quote.title)
                Text(quote.unit).font(.note).foregroundStyle(.soft)
            }
            Spacer(minLength: 12)
            Text(quote.displayPrefix + Fmt.number(value, digits: quote.displayDigits...quote.displayDigits))
                .monospacedDigit()
            change
                .font(.note.monospacedDigit())
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var change: some View {
        if let previous, previous != 0 {
            let pct = (value - previous) / previous
            // 四捨五入後是 0.0% 的用灰色，不要紅綠
            Text(Fmt.percent(pct))
                .foregroundStyle(store.deltaColor(abs(pct) < 0.0005 ? 0 : value - previous))
        } else {
            Text("—").foregroundStyle(.faint)
        }
    }
}
