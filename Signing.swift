import Foundation
import CryptoKit
import CommonCrypto

/// yaylib の signing.go / jwt.go の移植。
enum Signing {

    /// yaylib: signedInfoSharedKey
    static let sharedKey = "yayZ1"
    /// yaylib: signedVersionPlatform（サーバーが最も寛容なため "yay_android" 固定）
    static let platform = "yay_android"

    struct SignedInfo {
        let timestamp: Int64
        let value: String // 小文字32文字MD5 hex
    }

    /// MD5(api_key + uuid + timestamp + "yayZ1")
    /// CryptoKitにはMD5が無いためCommonCryptoを使う。
    static func signedInfo(apiKey: String, uuid: String, timestamp: Int64) -> SignedInfo {
        let payload = apiKey + uuid + String(timestamp) + sharedKey
        let digest = md5(Data(payload.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return SignedInfo(timestamp: timestamp, value: hex)
    }

    /// signed_version = Base64(HMAC-SHA256("{platform}/{versionName}", key=apiVersionKey))
    static func signedVersion(apiVersionKey: String, apiVersionName: String) -> String {
        let payload = Data("\(platform)/\(apiVersionName)".utf8)
        let key = SymmetricKey(data: Data(apiVersionKey.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        return Data(mac).base64EncodedString()
    }

    /// X-Jwt: HS256、payload は {iat, exp=iat+ttl} のみ。有効期限は既定5秒。
    static func xJwt(apiVersionKey: String, now: Int64 = Int64(Date().timeIntervalSince1970), ttl: Int64 = 5) -> String {
        func b64url(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = b64url(Data(#"{"alg":"HS256"}"#.utf8))
        let payload = b64url(Data("{\"iat\":\(now),\"exp\":\(now + ttl)}".utf8))
        let signingInput = "\(header).\(payload)"
        let key = SymmetricKey(data: Data(apiVersionKey.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(signingInput.utf8), using: key)
        return "\(signingInput).\(b64url(Data(mac)))"
    }

    private static func md5(_ data: Data) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { ptr in
            _ = CC_MD5(ptr.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest
    }
}
