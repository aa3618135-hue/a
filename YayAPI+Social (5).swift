import Foundation

/// SNS機能（タイムライン/投稿/チャット/プロフィール）と通話の追加API。
/// yaylib gen の各APIに対応する。エンドポイントは gen/api_*.go の localVarPath 由来。
extension YayAPI {

    // MARK: - レスポンスゆる判定ユーティリティ

    /// 配列でも `{posts:[...]}` 形式でも拾えるようにする。
    func decodeList<T: Decodable>(_ type: T.Type, from data: Data) -> [T] {
        let decoder = JSONDecoder()
        if let direct = try? decoder.decode([T].self, from: data) { return direct }
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return [] }
        let candidateKeys = ["posts", "users", "data", "items", "results",
                             "chat_rooms", "chatRooms", "messages", "followings",
                             "followers", "conversations", "rooms",
                             "conference_call_users", "participants", "members"]
        for key in candidateKeys {
            if let arr = dict[key] as? [Any],
               let arrData = try? JSONSerialization.data(withJSONObject: arr),
               let decoded = try? decoder.decode([T].self, from: arrData) {
                return decoded
            }
        }
        return []
    }

    private func ensureSuccess(_ data: Data, _ http: HTTPURLResponse) throws {
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode,
                                body: String(data: data, encoding: .utf8) ?? "")
        }
    }

    // MARK: - タイムライン / 投稿（gen/api_posts.go）

    /// GET /v2/posts/recommended_timeline
    func recommendedTimeline(number: Int = 20) async throws -> [PostItem] {
        let data = try await get("/v2/posts/recommended_timeline?number=\(number)")
        return decodeList(PostItem.self, from: data)
    }

    /// GET /v2/posts/following_timeline
    func followingTimeline(number: Int = 20) async throws -> [PostItem] {
        let data = try await get("/v2/posts/following_timeline?number=\(number)")
        return decodeList(PostItem.self, from: data)
    }

    /// GET /v2/posts/user_timeline?user_id=
    func userTimeline(userID: Int64, number: Int = 20) async throws -> [PostItem] {
        let data = try await get("/v2/posts/user_timeline?user_id=\(userID)&number=\(number)")
        return decodeList(PostItem.self, from: data)
    }

    /// POST /v3/posts/new … X-Jwtヘッダー必須、ボディはフォーム（post_type/text）
    /// （yaylib examples/typescript/post.ts / gen/api_posts.go 参照）
    func createPost(text: String) async throws {
        _ = try await postForm("/v3/posts/new",
                               fields: ["post_type": "text", "text": text],
                               headers: ["X-Jwt": xJwt()])
    }

    /// POST /v2/posts/like … フォーム post_ids[]（yaylib gen/api_posts.go）
    func likePost(postID: Int64) async throws {
        _ = try await postForm("/v2/posts/like", fields: ["post_ids[]": String(postID)])
    }

    // MARK: - プロフィール / フォロー一覧（gen/api_users.go）

    /// GET /v2/users/{id}  … 自分のIDで呼べば自分のプロフィール
    func userProfile(id: Int64) async throws -> YayProfile {
        let data = try await get("/v2/users/\(id)")
        return try JSONDecoder().decode(YayProfile.self, from: data)
    }

    func myProfile() async throws -> YayProfile {
        try await userProfile(id: session.userID)
    }

    /// GET /v1/users/followings/chatable … チャット可能なフォロー中ユーザー（相手選択用）
    func chatableFollowings() async throws -> [YayUser] {
        let data = try await get("/v1/users/followings/chatable")
        var users = decodeList(YayUser.self, from: data)
        if users.isEmpty {
            // フォールバック: /v3/users/{id}/followings
            if session.userID != 0 {
                let fallback = try await get("/v3/users/\(session.userID)/followings")
                users = decodeList(YayUser.self, from: fallback)
            }
        }
        return users
    }

    /// GET /v3/users/{id}/followings
    func followings(userID: Int64) async throws -> [YayUser] {
        let data = try await get("/v3/users/\(userID)/followings")
        return decodeList(YayUser.self, from: data)
    }

    /// GET /v3/users/{id}/followers
    func followers(userID: Int64) async throws -> [YayUser] {
        let data = try await get("/v3/users/\(userID)/followers")
        return decodeList(YayUser.self, from: data)
    }

    // MARK: - チャット（gen/api_chat_rooms.go）

    /// GET /v1/chat_rooms/main_list
    func chatRooms() async throws -> [ChatRoom] {
        let data = try await get("/v1/chat_rooms/main_list")
        return decodeList(ChatRoom.self, from: data)
    }

    /// GET /v2/chat_rooms/{id}/messages
    func chatMessages(chatRoomID: Int64, number: Int = 30) async throws -> [ChatMessage] {
        let data = try await get("/v2/chat_rooms/\(chatRoomID)/messages?number=\(number)")
        return decodeList(ChatMessage.self, from: data).reversed()
    }

    /// POST /v3/chat_rooms/{id}/messages/new … フォーム text / message_type
    /// （yaylib gen/api_chat_rooms.go: message_type フィールド）
    func sendChatMessage(chatRoomID: Int64, text: String) async throws {
        _ = try await postForm("/v3/chat_rooms/\(chatRoomID)/messages/new",
                               fields: ["text": text, "message_type": "text"])
    }

    /// POST /v2/chat_rooms/{id}/messages/{message_id}/read
    func markMessageRead(chatRoomID: Int64, messageID: Int64) async throws {
        _ = try await postForm("/v2/chat_rooms/\(chatRoomID)/messages/\(messageID)/read", fields: [:])
    }

    // MARK: - 通話まわりの追加（gen/api_calls.go）

    /// POST /v1/calls/conference_calls/{call_id}/invite … フォーム user_ids[]
    func inviteUserToConference(callID: Int64, userID: Int64) async throws {
        _ = try await postForm("/v1/calls/conference_calls/\(callID)/invite",
                               fields: ["user_ids[]": String(userID)])
    }

    /// GET /v1/calls/{call_id}/users/invitable
    func invitableUsers(callID: Int64) async throws -> [YayUser] {
        let data = try await get("/v1/calls/\(callID)/users/invitable")
        return decodeList(YayUser.self, from: data)
    }

    /// GET /v2/calls/conferences/{call_id} … 枠に入っている参加者一覧を取得する。
    /// レスポンス: { conference_call: { conference_call_users: [User], max_participants, agora_channel } }
    func conferenceInfo(callID: Int64) async throws -> ConferenceInfo {
        let data = try await get("/v2/calls/conferences/\(callID)")
        return Self.parseConferenceInfo(from: data)
    }

    static func parseConferenceInfo(from data: Data) -> ConferenceInfo {
        let decoder = JSONDecoder()
        // 1) { conference_call: { conference_call_users: [...] } } 形式
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cc = obj["conference_call"] as? [String: Any] {
            var users: [YayUser] = []
            if let arr = cc["conference_call_users"] as? [Any],
               let arrData = try? JSONSerialization.data(withJSONObject: arr) {
                users = (try? decoder.decode([YayUser].self, from: arrData)) ?? []
            }
            let maxP = (cc["max_participants"] as? NSNumber)?.intValue ?? 0
            let channel = cc["agora_channel"] as? String
            var roles: [ConferenceRole] = []
            if let roleArr = cc["conference_call_user_roles"] as? [[String: Any]] {
                roles = roleArr.map { r in
                    ConferenceRole(userID: (r["user_id"] as? NSNumber)?.int64Value ?? 0,
                                   role: r["role"] as? String ?? "",
                                   isActive: r["active"] as? Bool ?? true)
                }
            }
            return ConferenceInfo(users: users, maxParticipants: maxP, agoraChannel: channel, roles: roles)
        }
        // 2) 配列直返し / conference_call_users 直下などのフォールバック
        let tmp = YayAPI.decodeListStatic(YayUser.self, from: data)
        return ConferenceInfo(users: tmp, maxParticipants: 0, agoraChannel: nil)
    }

    /// decodeList の静的版（静的パーサから使うフォールバック用）
    static func decodeListStatic<T: Decodable>(_ type: T.Type, from data: Data) -> [T] {
        let decoder = JSONDecoder()
        if let direct = try? decoder.decode([T].self, from: data) { return direct }
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return [] }
        for key in ["conference_call_users", "participants", "users", "members", "data", "items"] {
            if let arr = dict[key] as? [Any],
               let arrData = try? JSONSerialization.data(withJSONObject: arr),
               let decoded = try? decoder.decode([T].self, from: arrData) {
                return decoded
            }
        }
        return []
    }

    /// POST /v3/calls/conference_calls/{call_id}/kick … フォーム ban / uuid
    /// （yaylib gen/api_calls.go。uuidは対象者の conference_call_user_uuid）
    func kickFromConference(callID: Int64, uuid: String, ban: Bool = false) async throws {
        _ = try await postForm("/v3/calls/conference_calls/\(callID)/kick",
                               fields: ["ban": ban ? "true" : "false", "uuid": uuid])
    }

    /// 通話を開始して call_id を返す（start_conference_call のレスポンスから抽出）
    func startConferenceCallID() async throws -> Int64 {
        let data = try await startConferenceCall()
        if let decoded = try? JSONDecoder().decode(CallRefResponse.self, from: data), decoded.id != 0 {
            return decoded.id
        }
        return 0
    }
}
