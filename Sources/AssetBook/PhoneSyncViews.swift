import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)

/// Mac 設定：同步到 iPhone 的開關
struct PhoneSyncSection: View {
    let store: PortfolioStore
    @State private var sync = PhoneSync.shared

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { sync.isEnabled }, set: { on in
                sync.isEnabled = on
                if on { store.publishToPhone() }
            })) {
                SettingsRow("同步到 iPhone", "iphone", .blue, detail: detail)
            }
            if let error = sync.errorMessage, sync.isEnabled {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("iPhone")
        } footer: {
            Text("打開後，每次存檔會放一份到你自己 iCloud 雲碟的「AssetBook」資料夾，iPhone 版只能看、不能改。關掉後就不再更新；已經放上去的檔案可以在 iCloud 雲碟裡刪除。")
        }
    }

    private var detail: String {
        guard sync.isEnabled else { return "關閉，資料只在這台 Mac 上" }
        if let d = sync.lastPublished { return "已放到 iCloud 雲碟 · \(d.formatted(date: .omitted, time: .shortened))" }
        return "透過 iCloud 雲碟"
    }
}

#else

/// 選 iCloud 雲碟資料夾的按鈕
private struct PickFolderButton: View {
    @Environment(\.portfolio) private var store
    let title: String
    @State private var picking = false

    var body: some View {
        Button(title) { picking = true }
            .disabled(PhoneSync.shared.isSyncing)
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                Task { await PhoneSync.shared.link(url, store: store) }
            }
    }
}

/// 第一次打開：說明怎麼連到 Mac 的資料
struct ConnectView: View {
    private var sync: PhoneSync { .shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("看 Mac 上的資產").font(.largeTitle.weight(.medium))
                    Text("資料走你自己的 iCloud 雲碟，手機上只能看，要修改請到 Mac。")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 20) {
                    step(1, "在 Mac 打開同步", "AssetBook › 設定 › 同步到 iPhone")
                    step(2, "在這裡選資料夾", "iCloud 雲碟裡的「AssetBook」，選一次就會記住")
                }
                VStack(spacing: 12) {
                    PickFolderButton(title: "選擇資料夾")
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                    if sync.isSyncing {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("讀取中，第一次要從 iCloud 下載") }
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if let error = sync.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(.orange)
                    }
                }
            }
            .padding(24)
            .padding(.top, 48)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color.groupedBackground)
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(n)").font(.body.monospacedDigit()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// iPhone 的設定：只有顯示偏好和同步狀態
struct PhoneSettingsView: View {
    @Environment(\.portfolio) private var store
    @State private var confirmUnlink = false
    private var sync: PhoneSync { .shared }

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                LabeledContent("Mac 上次修改", value: sync.sourceDate.map(Self.format) ?? "—")
                LabeledContent("手機上次檢查", value: sync.lastChecked.map(Self.format) ?? "—")
                if let error = sync.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
                Button {
                    Task { await sync.refresh(store: store) }
                } label: {
                    HStack {
                        Text("立即同步")
                        if sync.isSyncing { Spacer(); ProgressView() }
                    }
                }
                .disabled(sync.isSyncing || !sync.isLinked)
                PickFolderButton(title: "重新選擇資料夾")
            } header: {
                Text("同步")
            } footer: {
                Text("手機上只能看。要記錄或修改請到 Mac，存檔後通常幾秒到幾分鐘會出現在這裡。")
            }

            Section("顯示") {
                Toggle("隱藏金額", isOn: $store.hideAmounts)
                Picker("外觀", selection: $store.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                Picker("漲跌顏色", selection: $store.redMeansUp) {
                    Text("紅漲綠跌").tag(true)
                    Text("綠漲紅跌").tag(false)
                }
            }

            Section {
                Button("移除這支手機上的資料", role: .destructive) { confirmUnlink = true }
                    .confirmationDialog("移除這支手機上的資料？", isPresented: $confirmUnlink, titleVisibility: .visible) {
                        Button("移除", role: .destructive) { sync.unlink(store: store) }
                    } message: {
                        Text("Mac 和 iCloud 雲碟上的資料不受影響，之後可以再連接。")
                    }
            }
        }
        .navigationTitle("設定")
    }

    private static func format(_ d: Date) -> String {
        d.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
    }
}

#endif
