import Foundation

/// yaylib（Go）の Swift 移植。
/// 参照: client.go（定数・ヘッダー）、transport.go（認可/リフレッシュ）、
///       auth.go（Web優先ログイン）、signing.go、gen/api_calls.go（通話API）
final class YayAPI {

    struct Config {
        // client.go の Default* 定数
        var baseURL = "https://api.yay.space"
        var apiKey = "ccd59ee269c01511ba763467045c115779fcae3050238a252f1bd1a4b65cfec6"
        var webAPIKey = "e9f1ae4c4470f29a92c0168dc42b13637cc332692103f23e626bc2b016f66603"
        var apiVersionKey = "34c8c1cdf29b46a492e8ec58e6db37ec"
        var apiVersionName = "4.26"
        var appVersion = "4.26.1"
        var connectionType = "wifi"
        var connectionSpeed = "0 kbps"
        var acceptLanguage = "ja"

        var userAgent: String { "android 11 (3.5x 1440x2960 Galaxy S9)" }
        var deviceInfo: String { "yay \(appVersion) \(userAgent)" }
    }

    struct LoginResponse: Decodable {
        let userId: Int64?
        let accessToken: String?
        let refreshToken: String?
        // サーバーは snake_case / camelCase 混在のため両対応
        enum CodingKeys: String, CodingKey {
            case userId = "user_id", userIdAlt = "userId"
            case accessToken = "access_token", accessTokenAlt = "accessToken"
            case refreshToken = "refresh_token", refreshTokenAlt = "refreshToken"
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            userId = (try? c.decode(Int64.self, forKey: .userId)) ?? (try? c.decode(Int64.self, forKey: .userIdAlt))
            accessToken = (try? c.decode(String.self, forKey: .accessToken)) ?? (try? c.decode(String.self, forKey: .accessTokenAlt))
            refreshToken = (try? c.decode(String.self, forKey: .refreshToken)) ?? (try? c.decode(String.self, forKey: .refreshTokenAlt))
        }
    }

    struct TimestampResponse: Decodable {
        let time: Int64?
        let ipAddress: String?
        enum CodingKeys: String, CodingKey {
            case time, ipAddress = "ip_address"
        }
    }

    enum APIError: LocalizedError {
        case http(status: Int, body: String)
        case decode(String)
        case noToken

        var errorDescription: String? {
            switch self {
            case .http(let status, let body): return "HTTP \(status): \(body.prefix(300))"
            case .decode(let msg): return "レスポンス解析失敗: \(msg)"
            case .noToken: return "トークンがありません（ログインしてください）"
            }
        }
    }

    let config: Config
    let session: SessionStore

    init(config: Config = Config(), session: SessionStore) {
        self.config = config
        self.session = session
    }

    // MARK: - ヘッダー注入（transport.go setHeaders 相当）

    func authorizedRequest(_ request: URLRequest, bearer: Bool = true) -> URLRequest {
        var r = request
        func setIfAbsent(_ field: String, _ value: String) {
            if r.value(forHTTPHeaderField: field) == nil { r.setValue(value, forHTTPHeaderField: field) }
        }
        setIfAbsent("User-Agent", config.userAgent)
        setIfAbsent("X-App-Version", config.apiVersionName)
        setIfAbsent("X-Device-Info", config.deviceInfo)
        setIfAbsent("X-Device-UUID", session.deviceUUID)
        setIfAbsent("X-Connection-Type", config.connectionType)
        setIfAbsent("X-Connection-Speed", config.connectionSpeed)
        setIfAbsent("Accept-Language", config.acceptLanguage)
        // X-Timestamp はリクエストごとに常に最新値で上書き
        r.setValue(String(Int64(Date().timeIntervalSince1970)), forHTTPHeaderField: "X-Timestamp")
        if r.value(forHTTPHeaderField: "Content-Type") == nil {
            r.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }
        if r.value(forHTTPHeaderField: "Authorization") == nil, bearer, !session.accessToken.isEmpty {
            r.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        }
        return r
    }

    /// oauth/token 用: Authorization: Basic base64(apiKey)
    private func basicRequest(_ request: URLRequest) -> URLRequest {
        var r = authorizedRequest(request, bearer: false)
        r.setValue("Basic " + Data(config.apiKey.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        return r
    }

    // MARK: - 低レベル実行（401→自動リフレッシュ→再送: transport.go attemptOnce 相当）

    func execute(_ request: URLRequest, auth: (URLRequest) -> URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: auth(request))
        guard let http = response as? HTTPURLResponse else {
            throw APIError.decode("non-HTTP response")
        }
        if http.statusCode == 401, !request.url!.path.contains("/oauth/token") {
            // リフレッシュして1回だけ再送
            if (try? await refreshTokens()) != nil {
                let (data2, response2) = try await URLSession.shared.data(for: auth(request))
                if let http2 = response2 as? HTTPURLResponse {
                    return (data2, http2)
                }
            }
        }
        return (data, http)
    }

    func get(_ path: String) async throws -> Data {
        let url = URL(string: config.baseURL + path)!
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        let (data, http) = try await execute(req) { self.authorizedRequest($0) }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    /// application/x-www-form-urlencoded でPOSTする。
    /// yaylib の gen は多くのPOSTをフォーム形式で送る（posts/new, messages/new, calls/* 等）ため、
    /// JSONではなくこちらを使うエンドポイントが増えている。
    func postForm(_ path: String, fields: [String: String], headers: [String: String] = [:]) async throws -> Data {
        let url = URL(string: config.baseURL + path)!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let bodyString = fields.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        req.httpBody = Data(bodyString.utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, http) = try await execute(req) { self.authorizedRequest($0) }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    func postJSON(_ path: String, body: [String: Any]) async throws -> Data {
        let url = URL(string: config.baseURL + path)!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, http) = try await execute(req) { self.authorizedRequest($0) }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    // MARK: - 認証（auth.go 相当）

    /// Web優先ログイン: POST /v2/users/login_with_email（WebAPIキー）
    /// 401のときだけアプリログイン POST /v3/users/login_with_email にフォールバック。
    func loginWithEmail(email: String, password: String, twoFACode: String? = nil) async throws -> LoginResponse {
        do {
            return try await loginWeb(email: email, password: password, twoFACode: twoFACode)
        } catch APIError.http(let status, _) where status == 401 {
            return try await loginApp(email: email, password: password, twoFACode: twoFACode)
        }
    }

    private func loginWeb(email: String, password: String, twoFACode: String?) async throws -> LoginResponse {
        var payload: [String: Any] = [
            "email": email,
            "password": password,
            "api_key": config.webAPIKey,
            "uuid": session.deviceUUID,
        ]
        if let twoFACode = twoFACode, !twoFACode.isEmpty { payload["two_fa_code"] = twoFACode }

        let url = URL(string: config.baseURL + "/v2/users/login_with_email")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        // auth.go: ログインは素のHTTPで送る（Bearerやアプリ用ヘッダーを付けない）
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("YayWeb \(config.appVersion)", forHTTPHeaderField: "Agent")
        req.setValue("Yay \(config.appVersion) Web (\(ua))", forHTTPHeaderField: "X-Device-Info")

        let (data, response) = try await URLSession.shared.data(for: req)
        let http = response as! HTTPURLResponse
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        let decoded = try JSONDecoder().decode(LoginResponse.self, from: data)
        acceptLogin(email: email, response: decoded)
        return decoded
    }

    private func loginApp(email: String, password: String, twoFACode: String?) async throws -> LoginResponse {
        var payload: [String: Any] = [
            "email": email,
            "password": password,
            "api_key": config.apiKey,
            "uuid": session.deviceUUID,
        ]
        if let twoFACode = twoFACode, !twoFACode.isEmpty { payload["two_fa_code"] = twoFACode }
        let data = try await postJSON("/v3/users/login_with_email", body: payload)
        let decoded = try JSONDecoder().decode(LoginResponse.self, from: data)
        acceptLogin(email: email, response: decoded)
        return decoded
    }

    private func acceptLogin(email: String, response: LoginResponse) {
        session.saveLogin(
            email: email,
            userID: response.userId ?? 0,
            accessToken: response.accessToken ?? "",
            refreshToken: response.refreshToken ?? ""
        )
    }

    /// POST /api/v1/oauth/token（grant_type=refresh_token、Basic認証）
    func refreshTokens() async throws {
        guard !session.refreshToken.isEmpty else { throw APIError.noToken }
        let url = URL(string: config.baseURL + "/api/v1/oauth/token")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let body: [String: Any] = [
            "grant_type": "refresh_token",
            "refresh_token": session.refreshToken,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: basicRequest(req))
        let http = response as! HTTPURLResponse
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        let decoded = try JSONDecoder().decode(LoginResponse.self, from: data)
        session.saveLogin(
            email: session.email,
            userID: decoded.userId ?? session.userID,
            accessToken: decoded.accessToken ?? session.accessToken,
            refreshToken: decoded.refreshToken ?? session.refreshToken
        )
    }

    // MARK: - 署名用タイムスタンプ（signing.go GenerateSignedInfo 相当）

    func signedInfo() async throws -> Signing.SignedInfo {
        let data = try await get("/v2/users/timestamp")
        let ts = try JSONDecoder().decode(TimestampResponse.self, from: data)
        let serverTime = ts.time ?? Int64(Date().timeIntervalSince1970)
        return Signing.signedInfo(apiKey: config.apiKey, uuid: session.deviceUUID, timestamp: serverTime)
    }

    func signedVersion() -> String {
        Signing.signedVersion(apiVersionKey: config.apiVersionKey, apiVersionName: config.apiVersionName)
    }

    func xJwt() -> String {
        Signing.xJwt(apiVersionKey: config.apiVersionKey)
    }

    // MARK: - 通話API（gen/api_calls.go 相当）

    /// POST /v2/calls/invite （yaylib gen: フォーム形式 chat_room_id / room_id）
    func inviteToCall(chatRoomID: Int64? = nil, roomID: Int64? = nil) async throws {
        var fields: [String: String] = [:]
        if let chatRoomID = chatRoomID { fields["chat_room_id"] = String(chatRoomID) }
        if let roomID = roomID { fields["room_id"] = String(roomID) }
        _ = try await postForm("/v2/calls/invite", fields: fields)
    }

    /// POST /v2/calls/start_conference_call … フォーム形式（call_sid/conference_idは任意）
    func startConferenceCall() async throws -> Data {
        try await postForm("/v2/calls/start_conference_call", fields: [:])
    }

    /// GET /v2/calls/conferences/{call_id}
    func conferenceCall(id: Int64) async throws -> Data {
        try await get("/v2/calls/conferences/\(id)")
    }

    /// POST /v1/calls/leave_conference_call （yaylib gen: フォーム conference_id 等）
    func leaveConferenceCall(callID: Int64) async throws {
        _ = try await postForm("/v1/calls/leave_conference_call",
                               fields: ["conference_id": String(callID)])
    }

    /// POST /v1/calls/leave_agora_channel （yaylib gen: フォーム conference_id / user_id）
    func leaveAgoraChannel(callID: Int64) async throws {
        _ = try await postForm("/v1/calls/leave_agora_channel",
                               fields: ["conference_id": String(callID),
                                        "user_id": String(session.userID)])
    }

    /// GET /v3/calls/{call_id}/agora_rtm_token — Agora参加用トークン
    func agoraRTMToken(callID: Int64) async throws -> Data {
        try await get("/v3/calls/\(callID)/agora_rtm_token")
    }

    /// GET /v1/calls/phone_status/{opponent_id}
    func phoneStatus(opponentID: Int64) async throws -> Data {
        try await get("/v1/calls/phone_status/\(opponentID)")
    }

    /// POST /v1/calls/action_signature/generate … フォーム形式
    /// （signing.go GenerateCallActionSignature 相当）
    func generateCallActionSignature(conferenceID: Int64, targetUserUUID: String, action: String) async throws -> Data {
        try await postForm("/v1/calls/action_signature/generate", fields: [
            "conference_id": String(conferenceID),
            "target_user_uuid": targetUserUUID,
            "action": action,
        ])
    }
}
