import Foundation
import Security

/// yaylib の SessionStore 相当。
/// - アクセス/リフレッシュトークン: Keychain
/// - デバイスUUID・ユーザーID・メール: UserDefaults
final class SessionStore: ObservableObject {

    @Published var isLoggedIn: Bool = false
    @Published var userID: Int64 = 0

    private let uuidKey = "yaycall.deviceUUID"
    private let userIDKey = "yaycall.userID"
    private let emailKey = "yaycall.email"
    private let accessKey = "yaycall.accessToken"
    private let refreshKey = "yaycall.refreshToken"
    private let accountsKey = "yaycall.accounts"

    /// 複数アカウント用の保存項目（パスワードは Keychain に別保存）。
    struct SavedAccount: Codable, Equatable {
        var email: String
        var nickname: String
    }

    /// 登録済みアカウント一覧（UserDefaults に JSON で保存）。
    var savedAccounts: [SavedAccount] {
        get {
            guard let data = UserDefaults.standard.data(forKey: accountsKey),
                  let list = try? JSONDecoder().decode([SavedAccount].self, from: data) else { return [] }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: accountsKey)
            }
        }
    }

    func savedPassword(for email: String) -> String {
        Self.readKeychain(account: "account.password." + email) ?? ""
    }

    func addAccount(email: String, password: String, nickname: String) {
        var list = savedAccounts.filter { $0.email != email }
        list.append(SavedAccount(email: email, nickname: nickname.isEmpty ? email : nickname))
        savedAccounts = list
        Self.writeKeychain(account: "account.password." + email, value: password)
    }

    func removeAccount(email: String) {
        savedAccounts = savedAccounts.filter { $0.email != email }
        Self.writeKeychain(account: "account.password." + email, value: "")
    }

    /// なければ生成して固定する（yaylib の deviceUUIDSnapshot 相当）。
    var deviceUUID: String {
        if let existing = UserDefaults.standard.string(forKey: uuidKey), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        UserDefaults.standard.set(generated, forKey: uuidKey)
        return generated
    }

    var email: String {
        get { UserDefaults.standard.string(forKey: emailKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: emailKey) }
    }

    var accessToken: String {
        get { Self.readKeychain(account: accessKey) ?? "" }
        set { Self.writeKeychain(account: accessKey, value: newValue) }
    }

    var refreshToken: String {
        get { Self.readKeychain(account: refreshKey) ?? "" }
        set { Self.writeKeychain(account: refreshKey, value: newValue) }
    }

    init() {
        self.userID = Int64(UserDefaults.standard.integer(forKey: userIDKey))
        self.isLoggedIn = !accessToken.isEmpty
    }

    func saveLogin(email: String, userID: Int64, accessToken: String, refreshToken: String) {
        self.email = email
        self.userID = userID
        UserDefaults.standard.set(Int(userID), forKey: userIDKey)
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.isLoggedIn = !accessToken.isEmpty
    }

    func clear() {
        accessToken = ""
        refreshToken = ""
        userID = 0
        UserDefaults.standard.removeObject(forKey: userIDKey)
        isLoggedIn = false
    }

    /// 現在のログイン情報を後で戻せるように取り出す。
    func snapshot() -> (email: String, userID: Int64, accessToken: String, refreshToken: String) {
        (email, userID, accessToken, refreshToken)
    }

    // MARK: - Keychain

    private static func readKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.example.yaycall",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeKeychain(account: String, value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.example.yaycall",
            kSecAttrAccount as String: account,
        ]
        if value.isEmpty {
            SecItemDelete(base as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(base as CFDictionary, update as CFDictionary) == errSecSuccess {
            return
        }
        var add = base
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }
}
