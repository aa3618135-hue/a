import Foundation

/// yaylib の gen モデルに対する、寛容な（キーが違っても拾う）Swiftモデル。
/// サーバーは snake_case / camelCase が混在するため、主要キーと代替キーを両方試す。

enum FlexKey {
    static func string(_ c: KeyedDecodingContainer<DynamicKey>, _ keys: [String]) -> String {
        for k in keys {
            if let v = try? c.decode(String.self, forKey: DynamicKey(k)) { return v }
            if let v = try? c.decode(Int64.self, forKey: DynamicKey(k)) { return String(v) }
        }
        return ""
    }
    static func int64(_ c: KeyedDecodingContainer<DynamicKey>, _ keys: [String]) -> Int64 {
        for k in keys {
            if let v = try? c.decode(Int64.self, forKey: DynamicKey(k)) { return v }
            if let v = try? c.decode(Int.self, forKey: DynamicKey(k)) { return Int64(v) }
            if let s = try? c.decode(String.self, forKey: DynamicKey(k)), let v = Int64(s) { return v }
        }
        return 0
    }
    static func bool(_ c: KeyedDecodingContainer<DynamicKey>, _ keys: [String]) -> Bool {
        for k in keys {
            if let v = try? c.decode(Bool.self, forKey: DynamicKey(k)) { return v }
        }
        return false
    }
}

struct DynamicKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}

struct YayUser: Identifiable, Decodable, Hashable {
    let id: Int64
    let nickname: String
    let profileImageURL: String
    let username: String
    let uuid: String
    let bio: String
    let followersCount: Int64
    let followingsCount: Int64
    let postsCount: Int64
    let prefecture: String
    let isVIP: Bool

    init(id: Int64, nickname: String, profileImageURL: String = "",
         username: String = "", uuid: String = "", bio: String = "",
         followersCount: Int64 = 0, followingsCount: Int64 = 0, postsCount: Int64 = 0,
         prefecture: String = "", isVIP: Bool = false) {
        self.id = id; self.nickname = nickname; self.profileImageURL = profileImageURL
        self.username = username; self.uuid = uuid; self.bio = bio
        self.followersCount = followersCount; self.followingsCount = followingsCount
        self.postsCount = postsCount; self.prefecture = prefecture; self.isVIP = isVIP
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        id = FlexKey.int64(c, ["id", "user_id", "userId"])
        nickname = FlexKey.string(c, ["nickname", "nick_name", "name"])
        username = FlexKey.string(c, ["username"])
        profileImageURL = FlexKey.string(c, ["profile_image_url", "profileImageUrl", "avatar_url", "image_url", "thumbnail_url", "profile_icon", "profile_icon_thumbnail"])
        uuid = FlexKey.string(c, ["uuid"])
        bio = FlexKey.string(c, ["biography", "bio", "description", "introduction"])
        followersCount = FlexKey.int64(c, ["followers_count", "follower_count", "followersCount"])
        followingsCount = FlexKey.int64(c, ["followings_count", "following_count", "followingsCount"])
        postsCount = FlexKey.int64(c, ["posts_count", "postsCount"])
        prefecture = FlexKey.string(c, ["prefecture"])
        isVIP = FlexKey.bool(c, ["is_vip", "vip"])
    }
}

struct PostItem: Identifiable, Decodable {
    let id: Int64
    let text: String
    let author: YayUser?
    let createdAt: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        id = FlexKey.int64(c, ["id", "post_id", "postId"])
        text = FlexKey.string(c, ["text", "content", "body"])
        author = try? c.decodeIfPresent(YayUser.self, forKey: DynamicKey("user"))
        createdAt = FlexKey.string(c, ["created_at", "createdAt"])
    }
}

struct ChatRoom: Identifiable, Decodable {
    let id: Int64
    let displayName: String
    let opponent: YayUser?
    let lastMessage: String
    let unreadCount: Int64

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        id = FlexKey.int64(c, ["id", "chat_room_id", "chatRoomId"])
        opponent = (try? c.decodeIfPresent(YayUser.self, forKey: DynamicKey("user")))
            ?? (try? c.decode(YayUser.self, forKey: DynamicKey("opponent")))
            ?? (try? c.decode(YayUser.self, forKey: DynamicKey("partner")))
        let name = FlexKey.string(c, ["name", "title"])
        displayName = !name.isEmpty ? name : (opponent?.nickname ?? "")
        lastMessage = FlexKey.string(c, ["last_message", "lastMessage", "latest_message"])
        unreadCount = FlexKey.int64(c, ["unread_count", "unreadCount"])
    }
}

struct ChatMessage: Identifiable, Decodable {
    let id: Int64
    let text: String
    let senderID: Int64
    let createdAt: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        id = FlexKey.int64(c, ["id", "message_id", "messageId"])
        text = FlexKey.string(c, ["text", "content", "body", "message"])
        senderID = FlexKey.int64(c, ["sender_id", "user_id", "senderId", "userId"])
        createdAt = FlexKey.string(c, ["created_at", "createdAt"])
    }
}

struct YayProfile: Decodable {
    let id: Int64
    let nickname: String
    let bio: String
    let followersCount: Int64
    let followingsCount: Int64
    let profileImageURL: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        id = FlexKey.int64(c, ["id", "user_id", "userId"])
        nickname = FlexKey.string(c, ["nickname", "nick_name", "name", "username"])
        bio = FlexKey.string(c, ["biography", "bio", "description", "introduction", "profile_text", "profileText"])
        followersCount = FlexKey.int64(c, ["followers_count", "follower_count", "followersCount"])
        followingsCount = FlexKey.int64(c, ["followings_count", "following_count", "followingsCount"])
        profileImageURL = FlexKey.string(c, ["profile_image_url", "profileImageUrl", "avatar_url", "image_url"])
    }
}

/// 通話開始レスポンス（id / call_id どちらでも拾う）
struct CallRefResponse: Decodable {
    let id: Int64
    let channel: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        id = FlexKey.int64(c, ["id", "call_id", "callId", "conference_id"])
        let ch = FlexKey.string(c, ["channel", "channel_name", "channel_id", "agora_channel"])
        channel = ch.isEmpty ? nil : ch
    }
}

/// 通話（会議）の参加者・枠の上限・Agora チャンネル・役割。
/// GET /v2/calls/conferences/{call_id} を parseConferenceInfo で解析した結果。
struct ConferenceInfo {
    let users: [YayUser]
    let maxParticipants: Int
    let agoraChannel: String?
    let roles: [ConferenceRole]
}

/// 通話内の役割（host / moderator など）。
struct ConferenceRole {
    let userID: Int64
    let role: String
    let isActive: Bool
}

/// GET /v3/calls/{call_id}/agora_rtm_token のレスポンス
struct AgoraTokenResponse: Decodable {
    let token: String?
    let channel: String?
    let uid: Int64?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        let t = FlexKey.string(c, ["token", "agora_token", "rtm_token"])
        token = t.isEmpty ? nil : t
        let ch = FlexKey.string(c, ["channel", "channel_name", "channel_id", "agora_channel"])
        channel = ch.isEmpty ? nil : ch
        let u = FlexKey.int64(c, ["uid", "user_id", "agora_uid"])
        uid = u == 0 ? nil : u
    }
}
