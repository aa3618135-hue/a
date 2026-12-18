import Foundation
import WebKit

/// JS ↔ Swift の橋渡し。
/// - JS側: `window.webkit.messageHandlers.yay.postMessage({id, method, params})`
/// - Swiftは非同期でAPIを呼び、結果を `window.__yayResolve(id, {ok, data})` で返す。
/// 実装しているメソッド: yayLogin / yayStatus / yayLogout / myProfile /
/// recommendedTimeline / followingTimeline / chatRooms / chatMessages /
/// sendChatMessage / chatableFollowings / conferenceInfo /
/// agoraJoin / agoraLeave / agoraMute / agoraVideo / agoraSpeaker / agoraStatus / agoraSpeak
final class YayBridge: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {

    static let handlerName = "yay"

    private let api: YayAPI
    private weak var webView: WKWebView?

    init(api: YayAPI) {
        self.api = api
    }

    func attach(to webView: WKWebView) {
        self.webView = webView
    }

    // MARK: - メッセージ受信（replyあり／なし両対応）

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any],
              let id = body["id"] as? String,
              let method = body["method"] as? String else {
            replyHandler(["ok": false, "error": "リクエスト形式が不正です"], nil)
            return
        }
        let params = body["params"] as? [String: Any] ?? [:]
        Task {
            let result = await call(method: method, params: params)
            replyHandler(result, nil)
        }
    }

    /// 古いiOSやWKScriptMessageHandlerのみの環境向け（返り値はJSのグローバル関数経由で返す）。
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        userContentController(userContentController, didReceive: message) { result, _ in
            guard let body = message.body as? [String: Any],
                  let id = body["id"] as? String,
                  let json = Self.jsonString(result) else { return }
            let script = "window.__yayResolve && window.__yayResolve(\(Self.jsString(id)), \(json));"
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(script, completionHandler: nil)
            }
        }
    }

    // MARK: - メソッド実装

    /// Agora（UI と状態）の操作はメインスレッドで行う。
    /// MainActor.run は戻り値に Sendable を要求するため、辞書を返せるように continuation で実装する。
    private func onMain<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume(returning: body()) }
        }
    }

    private func call(method: String, params: [String: Any]) async -> [String: Any] {
        do {
            switch method {
            case "yayLogin":
                let email = params["email"] as? String ?? ""
                let password = params["password"] as? String ?? ""
                let twoFA = params["two_fa_code"] as? String
                let login = try await api.loginWithEmail(email: email, password: password,
                                                         twoFACode: (twoFA?.isEmpty ?? true) ? nil : twoFA)
                return ["ok": true, "data": [
                    "user_id": login.userId ?? api.session.userID,
                    "logged_in": !(login.accessToken ?? "").isEmpty,
                ]]

            case "yayStatus":
                return ["ok": true, "data": [
                    "logged_in": api.session.isLoggedIn,
                    "user_id": api.session.userID,
                    "email": api.session.email,
                ]]

            case "yayLogout":
                api.session.clear()
                return ["ok": true, "data": ["logged_in": false]]

            case "myProfile":
                let profile = try await api.myProfile()
                return ["ok": true, "data": [
                    "id": profile.id,
                    "nickname": profile.nickname,
                    "bio": profile.bio,
                    "followers": profile.followersCount,
                    "followings": profile.followingsCount,
                    "profile_image_url": profile.profileImageURL,
                ]]

            case "recommendedTimeline":
                let posts = try await api.recommendedTimeline(number: params["number"] as? Int ?? 20)
                return ["ok": true, "data": posts.map { Self.postDict($0) }]

            case "followingTimeline":
                let posts = try await api.followingTimeline(number: params["number"] as? Int ?? 20)
                return ["ok": true, "data": posts.map { Self.postDict($0) }]

            case "chatRooms":
                let rooms = try await api.chatRooms()
                return ["ok": true, "data": rooms.map { room in
                    [
                        "id": room.id,
                        "name": room.displayName,
                        "last_message": room.lastMessage,
                        "unread": room.unreadCount,
                        "opponent_id": room.opponent?.id ?? 0,
                        "opponent_nickname": room.opponent?.nickname ?? "",
                    ] as [String: Any]
                }]

            case "chatMessages":
                let roomID = Self.int64(params["chat_room_id"])
                let messages = try await api.chatMessages(chatRoomID: roomID, number: params["number"] as? Int ?? 30)
                return ["ok": true, "data": messages.map { msg in
                    [
                        "id": msg.id,
                        "text": msg.text,
                        "sender_id": msg.senderID,
                        "created_at": msg.createdAt,
                    ] as [String: Any]
                }]

            case "sendChatMessage":
                let roomID = Self.int64(params["chat_room_id"])
                let text = params["text"] as? String ?? ""
                try await api.sendChatMessage(chatRoomID: roomID, text: text)
                return ["ok": true, "data": ["sent": true]]

            case "subAccountMusic":
                // キープ入室中のアカウントから音楽を流す。pcm は 16bit PCM の base64。
                let base64 = params["pcm"] as? String ?? ""
                let sampleRate = params["sample_rate"] as? Int ?? 16000
                guard let data = Data(base64Encoded: base64), data.count >= 2 else {
                    return ["ok": false, "error": "音声データがありません"]
                }
                let count = data.count / 2
                var samples = [Int16](repeating: 0, count: count)
                data.withUnsafeBytes { raw in
                    let src = raw.bindMemory(to: Int16.self)
                    for i in 0..<count { samples[i] = Int16(littleEndian: src[i]) }
                }
                let pushed = await onMain {
                    samples.withUnsafeMutableBufferPointer { buffer -> Bool in
                        guard let base = buffer.baseAddress else { return false }
                        return AgoraManager.shared.pushMusic(base, count: count, sampleRate: sampleRate)
                    }
                }
                return ["ok": true, "data": ["pushed": pushed]]

            case "chatableFollowings":
                let users = try await api.chatableFollowings()
                return ["ok": true, "data": users.map { Self.userDict($0) }]

            case "conferenceInfo":
                let callID = Self.int64(params["call_id"])
                let info = try await api.conferenceInfo(callID: callID)
                return ["ok": true, "data": [
                    "max_participants": info.maxParticipants,
                    "agora_channel": info.agoraChannel ?? "",
                    "users": info.users.map { Self.userDict($0) },
                    "roles": info.roles.map { ["user_id": $0.userID, "role": $0.role, "active": $0.isActive] },
                ]]

            // MARK: Agora（音声・映像通話）

            case "agoraJoin":
                // 通話IDがあれば Yay! サーバーから Agora のトークン・チャンネル・UID を取得する
                var token = params["token"] as? String ?? ""
                var channel = params["channel"] as? String ?? ""
                var uid = UInt(Self.int64(params["uid"]))
                let callID = Self.int64(params["call_id"])
                if callID != 0 {
                    let data = try await api.agoraRTMToken(callID: callID)
                    if let info = try? JSONDecoder().decode(AgoraTokenResponse.self, from: data) {
                        if let t = info.token, !t.isEmpty { token = t }
                        if let c = info.channel, !c.isEmpty { channel = c }
                        if let u = info.uid, u != 0 { uid = UInt(u) }
                    }
                    if channel.isEmpty {
                        channel = try await api.conferenceInfo(callID: callID).agoraChannel ?? ""
                    }
                }
                if uid == 0 { uid = UInt(max(1, api.session.userID % 100000)) }
                return await onMain {
                    AgoraManager.shared.join(appID: params["app_id"] as? String ?? "",
                                             channel: channel, token: token, uid: uid)
                }

            case "agoraLeave":
                return await onMain { AgoraManager.shared.leave() }

            case "agoraMute":
                let muted = params["muted"] as? Bool ?? true
                return await onMain { AgoraManager.shared.setMuted(muted) }

            case "agoraVideo":
                let enabled = params["enabled"] as? Bool ?? false
                return await onMain { AgoraManager.shared.setVideo(enabled) }

            case "agoraSpeaker":
                let enabled = params["enabled"] as? Bool ?? true
                return await onMain { AgoraManager.shared.setSpeaker(enabled) }

            case "agoraStatus":
                return await onMain { AgoraManager.shared.status() }

            case "agoraSpeak":
                let text = params["text"] as? String ?? ""
                return await onMain { AgoraManager.shared.speak(text: text) }

            // MARK: 実際の通話への招待

            case "invitableUsers":
                let callID = Self.int64(params["call_id"])
                let users = try await api.invitableUsers(callID: callID)
                return ["ok": true, "data": ["users": users.map { Self.userDict($0) }]]

            case "inviteUser":
                let callID = Self.int64(params["call_id"])
                let userID = Self.int64(params["user_id"])
                try await api.inviteUserToConference(callID: callID, userID: userID)
                return ["ok": true, "data": ["invited": userID]]

            // MARK: 複数アカウント（端末内に保存）

            case "accountsList":
                let list = api.session.savedAccounts.map { ["email": $0.email, "nickname": $0.nickname] }
                return ["ok": true, "data": ["accounts": list]]

            case "accountAdd":
                let email = (params["email"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let password = params["password"] as? String ?? ""
                let nickname = params["nickname"] as? String ?? ""
                if email.isEmpty || password.isEmpty { return ["ok": false, "error": "メールアドレスとパスワードを入力してください"] }
                api.session.addAccount(email: email, password: password, nickname: nickname)
                return ["ok": true, "data": ["saved": email]]

            case "subAccountLeave":
                // 指定アカウントのキープ入室を退出する（user_id 省略時はすべて）
                let userID = Self.int64(params["user_id"])
                let count = await onMain {
                    AgoraManager.shared.leaveSubAccount(userID: userID)
                    return AgoraManager.shared.keptCount
                }
                return ["ok": true, "data": ["kept": count]]

            case "accountRemove":
                let email = params["email"] as? String ?? ""
                api.session.removeAccount(email: email)
                return ["ok": true, "data": ["removed": email]]

            case "subAccountEnter":
                // 登録済みの別アカウントで実際に通話へ入る。
                // 入室後しばらくして退出し、元のアカウントのログイン情報を戻す。
                let email = params["email"] as? String ?? ""
                let callID = Self.int64(params["call_id"])
                let appID = params["app_id"] as? String ?? ""
                let staySeconds = params["stay_seconds"] as? Double ?? 8
                // keep=true なら手動で退出するまで入室したままにする
                let keep = params["keep"] as? Bool ?? false
                let password = api.session.savedPassword(for: email)
                if email.isEmpty || password.isEmpty { return ["ok": false, "error": "このアカウントのパスワードが保存されていません"] }
                if callID == 0 { return ["ok": false, "error": "通話IDが必要です"] }

                let original = api.session.snapshot()
                // ログインを切り替えた後、失敗しても必ず元のアカウントに戻す。
                defer {
                    api.session.saveLogin(email: original.email, userID: original.userID,
                                          accessToken: original.accessToken, refreshToken: original.refreshToken)
                }
                let login = try await api.loginWithEmail(email: email, password: password)
                let myUserID = login.userId ?? api.session.userID

                // Agora のトークン・チャンネルを取得
                var token = ""
                var channel = try await api.conferenceInfo(callID: callID).agoraChannel ?? ""
                let tokenData = try await api.agoraRTMToken(callID: callID)
                if let info = try? JSONDecoder().decode(AgoraTokenResponse.self, from: tokenData) {
                    if let t = info.token, !t.isEmpty { token = t }
                    if let c = info.channel, !c.isEmpty { channel = c }
                }
                if channel.isEmpty { return ["ok": false, "error": "Agoraチャンネルが取得できませんでした"] }

                let subUID = UInt(max(1, myUserID % 100000))
                let joined = await onMain {
                    AgoraManager.shared.joinAsSubAccount(appID: appID, channel: channel,
                                                         token: token, uid: subUID, userID: myUserID, keep: keep)
                }
                // 参加できた場合だけしばらく入室し、退出する（keep=true は入室を保持する）。
                let joinedOK = joined["ok"] as? Bool == true
                    && (joined["data"] as? [String: Any])?["joined"] as? Bool != false
                if joinedOK && !keep {
                    let stay = max(1, min(staySeconds, 30))
                    try? await Task.sleep(nanoseconds: UInt64(stay * 1_000_000_000))
                    await onMain { AgoraManager.shared.leaveSubAccount() }
                }
                if joinedOK && keep {
                    return ["ok": true, "data": ["joined": true, "kept": true, "user_id": myUserID]]
                }
                return joined

            default:
                return ["ok": false, "error": "未対応のメソッドです: \(method)"]
            }
        } catch {
            return ["ok": false, "error": Self.message(for: error)]
        }
    }

    // MARK: - 変換ユーティリティ

    private static func int64(_ value: Any?) -> Int64 {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s) ?? 0 }
        return 0
    }

    private static func postDict(_ post: PostItem) -> [String: Any] {
        [
            "id": post.id,
            "text": post.text,
            "created_at": post.createdAt,
            "author": post.author.map(userDict) ?? [:],
        ]
    }

    private static func userDict(_ user: YayUser) -> [String: Any] {
        [
            "id": user.id,
            "nickname": user.nickname,
            "username": user.username,
            "uuid": user.uuid,
            "bio": user.bio,
            "profile_image_url": user.profileImageURL,
            "followers": user.followersCount,
            "followings": user.followingsCount,
            "posts": user.postsCount,
            "prefecture": user.prefecture,
            "is_vip": user.isVIP,
        ]
    }

    private static func message(for error: Error) -> String {
        if let apiError = error as? YayAPI.APIError {
            return apiError.errorDescription ?? "通信エラー"
        }
        return error.localizedDescription
    }

    private static func jsonString(_ value: Any?) -> String? {
        guard let value = value,
              let data = try? JSONSerialization.data(withJSONObject: value),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private static func jsString(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value])) ?? Data("[\"\"]".utf8)
        let array = String(data: data, encoding: .utf8) ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }
}
