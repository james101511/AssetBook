#if os(iOS)
import SwiftUI
import LocalAuthentication

/// iPhone：打開 App 要先通過 Face ID（或 Touch ID），不行時可以用手機密碼
@MainActor @Observable
final class PhoneLock {
    static let shared = PhoneLock()

    /// 預設開啟
    private(set) var isEnabled = UserDefaults.standard.object(forKey: key) as? Bool ?? true
    private(set) var isLocked: Bool
    /// 手機沒設密碼就沒有東西可以驗證，這時不鎖，免得打不開
    private(set) var isAvailable = PhoneLock.canAuthenticate()

    /// 已經開始驗證（或不用驗證）：可以在遮罩後面先把畫面準備好。
    /// 冷啟動時先跳 Face ID 再畫內容，掃臉的同時載入，不會一個等一個
    private(set) var canPrepareContent = false
    /// 剛通過驗證，系統的 Face ID 畫面還在收起來：這段時間 App 還不算回到前景，但不用再遮
    private(set) var justUnlocked = false

    @ObservationIgnored private var isAuthenticating = false
    /// 每次鎖上只自動跳一次驗證；取消後改由使用者按按鈕，不會一直跳
    @ObservationIgnored private var didPrompt = false

    private static let key = "requireUnlock"

    private init() {
        isLocked = (UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true) && Self.canAuthenticate()
        canPrepareContent = !isLocked
    }

    private static func canAuthenticate() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    /// 這支手機的驗證方式，用在文字上
    var methodName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "手機密碼"
        }
    }

    func lock() {
        isAvailable = Self.canAuthenticate()
        guard isEnabled, isAvailable else { return }
        isLocked = true
        justUnlocked = false
        didPrompt = false
    }

    func becameActive() async {
        justUnlocked = false
        guard isLocked else { canPrepareContent = true; return }
        guard !didPrompt else { return }
        await unlock()
    }

    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        didPrompt = true
        if await authenticate("打開資產簿") {
            justUnlocked = true
            isLocked = false
        }
    }

    /// 開關都要先驗證，別人拿到已解鎖的手機也不能直接關掉
    func setEnabled(_ on: Bool) async {
        guard on != isEnabled, await authenticate(on ? "開啟上鎖" : "關閉上鎖") else { return }
        justUnlocked = true
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.key)
    }

    private func authenticate(_ reason: String) async -> Bool {
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        async let result = LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        // 讓 Face ID 先跳出來，再開始畫後面的內容
        try? await Task.sleep(for: .milliseconds(50))
        canPrepareContent = true
        return (try? await result) ?? false
    }
}

/// 蓋在整個 App 上面：鎖住時要求解鎖；切到別的 App 時遮住內容，預覽圖才不會露出金額
private struct PhoneLockModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    private var lock: PhoneLock { .shared }

    func body(content: Content) -> some View {
        let covered = lock.isLocked || (lock.isEnabled && lock.isAvailable && scenePhase != .active && !lock.justUnlocked)
        Group {
            if lock.canPrepareContent { content } else { Color.groupedBackground.ignoresSafeArea() }
        }
            .accessibilityHidden(covered)
            .allowsHitTesting(!covered)
            .overlay {
                if covered {
                    VStack(spacing: 20) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 34, weight: .medium))
                            .foregroundStyle(.soft)
                        Text("資產簿").font(.title2.weight(.semibold))
                        Button("解鎖") { Task { await lock.unlock() } }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .opacity(lock.isLocked && scenePhase == .active ? 1 : 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.groupedBackground)
                    .ignoresSafeArea()
                    .transition(.identity)
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .background: lock.lock()
                case .active: Task { await lock.becameActive() }
                default: break
                }
            }
    }
}

extension View {
    func phoneLock() -> some View { modifier(PhoneLockModifier()) }
}
#endif
