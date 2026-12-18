import Foundation
import UIKit
import Combine
import AVFoundation
import AgoraRtcKit

/// Agora RTC（音声・映像通話）の接続を管理する。
/// GUI（WKWebView）からは YayBridge 経由で join / leave / ミュート / ビデオ / スピーカーを操作する。
final class AgoraManager: NSObject, ObservableObject, AgoraRtcEngineDelegate {

    static let shared = AgoraManager()

    @Published private(set) var connected = false
    @Published private(set) var channel = ""
    @Published private(set) var remoteUID: UInt = 0
    @Published var videoActive = false
    @Published private(set) var statusText = "未接続"

    private var engine: AgoraRtcEngineKit?
    private weak var localView: UIView?
    private weak var remoteView: UIView?
    private let speech = AVSpeechSynthesizer()
    // キープ中の別アカウント入室かどうか
    private(set) var connectedAsSubAccount = false
    // 同時にキープ入室している別アカウント（複数可）
    private var keptConnections: [Int64: AgoraRtcConnection] = [:]
    // キープ入室したアカウントから音楽を流すためのカスタム音声トラック
    private var musicTrackID: Int = 0
    // 読み上げ音声を Agora に送る設定（16kHz・モノラル・16bit）
    private let speechSampleRate = 16000
    private let speechChannels = 1

    private override init() { super.init() }

    // MARK: - 設定の保存

    var savedAppID: String {
        get { UserDefaults.standard.string(forKey: "agora.appID") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "agora.appID") }
    }

    // MARK: - 参加・退出

    func join(appID: String, channel: String, token: String, uid: UInt) -> [String: Any] {
        let appID = appID.isEmpty ? savedAppID : appID
        guard !appID.isEmpty else {
            return ["ok": false, "error": "Agora App ID がありません（agora.io で取得して入力してください）"]
        }
        guard !channel.isEmpty else {
            return ["ok": false, "error": "チャンネル名がありません"]
        }
        savedAppID = appID

        if engine == nil {
            engine = AgoraRtcEngineKit.sharedEngine(withAppId: appID, delegate: self)
        }
        guard let engine = engine else {
            return ["ok": false, "error": "Agora エンジンを初期化できません"]
        }

        engine.setChannelProfile(.communication)
        engine.enableAudio()
        engine.enableVideo()
        engine.setDefaultAudioRouteToSpeakerphone(true)
        engine.enableSpeakerphone(true)

        let options = AgoraRtcChannelMediaOptions()
        options.clientRoleType = .broadcaster
        options.channelProfile = .communication
        options.autoSubscribeAudio = true
        options.autoSubscribeVideo = true
        options.publishCameraTrack = videoActive
        options.publishMicrophoneTrack = true

        let result = engine.joinChannel(byToken: token.isEmpty ? nil : token,
                                        channelId: channel,
                                        uid: uid,
                                        mediaOptions: options) { [weak self] channel, uid, elapsed in
            DispatchQueue.main.async {
                self?.connected = true
                self?.channel = channel ?? ""
                self?.statusText = "接続中: \(channel ?? "") (uid \(uid))"
            }
        }
        if result != 0 {
            return ["ok": false, "error": "Agora への参加に失敗しました (code \(result))"]
        }
        self.channel = channel
        return ["ok": true, "data": ["joining": true, "channel": channel, "uid": uid]]
    }

    /// 登録済みの別アカウントとして通話に入る。
    /// keep=true なら joinChannelEx で同時入室（複数可）、false ならメイン接続として短時間入室する。
    func joinAsSubAccount(appID: String, channel: String, token: String, uid: UInt,
                          userID: Int64, keep: Bool = false) -> [String: Any] {
        let appID = appID.isEmpty ? savedAppID : appID
        guard !appID.isEmpty else {
            return ["ok": false, "error": "Agora App ID がありません（agora.io で取得して入力してください）"]
        }
        guard !channel.isEmpty else { return ["ok": false, "error": "チャンネル名がありません"] }
        savedAppID = appID
        if engine == nil {
            engine = AgoraRtcEngineKit.sharedEngine(withAppId: appID, delegate: self)
        }
        guard let engine = engine else { return ["ok": false, "error": "Agora エンジンを初期化できません"] }

        // キープ入室: メイン接続とは別の接続として同時に参加できる
        if keep {
            if keptConnections[userID] != nil {
                return ["ok": true, "data": ["joined": false, "note": "このアカウントはすでにキープ入室中です", "user_id": userID]]
            }
            engine.enableAudio()
            let options = AgoraRtcChannelMediaOptions()
            options.channelProfile = .communication
            options.clientRoleType = .broadcaster
            options.autoSubscribeAudio = true
            options.autoSubscribeVideo = false
            options.publishMicrophoneTrack = false
            options.publishCameraTrack = false

            let connection = AgoraRtcConnection()
            connection.channelId = channel
            connection.localUid = uid
            // 音楽を流せるようにカスタム音声トラックを用意して接続ごとに公開する
            if musicTrackID == 0 {
                let trackConfig = AgoraAudioTrackConfig()
                trackConfig.enableLocalPlayback = false
                musicTrackID = Int(engine.createCustomAudioTrack(.mixable, config: trackConfig))
            }
            if musicTrackID != 0 {
                options.publishCustomAudioTrack = true
                options.publishCustomAudioTrackId = musicTrackID
            }
            let result = engine.joinChannelEx(byToken: token.isEmpty ? nil : token,
                                              connection: connection,
                                              delegate: self,
                                              mediaOptions: options,
                                              joinSuccess: nil)
            if result != 0 {
                return ["ok": false, "error": "Agora への参加に失敗しました (code \(result))"]
            }
            keptConnections[userID] = connection
            return ["ok": true, "data": ["joined": true, "kept": true, "user_id": userID, "count": keptConnections.count]]
        }

        // 短時間入室: メイン接続を使う
        if connected {
            return ["ok": true, "data": ["joined": false, "note": "すでに通話に参加中です", "user_id": userID]]
        }
        var result = join(appID: appID, channel: channel, token: token, uid: uid)
        if result["ok"] as? Bool == true {
            connectedAsSubAccount = true
        }
        if var data = result["data"] as? [String: Any] {
            data["user_id"] = userID
            result["data"] = data
        }
        return result
    }

    /// 指定アカウントのキープ入室を退出する。userID が 0 ならすべて退出。
    func leaveSubAccount(userID: Int64 = 0) {
        if let engine = engine {
            if userID == 0 {
                for connection in keptConnections.values {
                    engine.leaveChannelEx(connection, leaveChannelBlock: nil)
                }
                keptConnections.removeAll()
                if musicTrackID != 0 {
                    engine.destroyCustomAudioTrack(musicTrackID)
                    musicTrackID = 0
                }
            } else if let connection = keptConnections.removeValue(forKey: userID) {
                engine.leaveChannelEx(connection, leaveChannelBlock: nil)
            }
        }
        if connectedAsSubAccount { _ = leave() }
    }

    /// キープ入室中のアカウントから音楽（PCM）を流す。
    /// 入室中の接続が無い場合は何もしない。16bit PCM（モノラル）を受け取る。
    func pushMusic(_ samples: UnsafeMutablePointer<Int16>, count: Int, sampleRate: Int) -> Bool {
        guard let engine = engine, musicTrackID != 0, !keptConnections.isEmpty else { return false }
        let result = engine.pushExternalAudioFrameRawData(samples,
                                                          samples: count,
                                                          sampleRate: sampleRate,
                                                          channels: 1,
                                                          trackId: musicTrackID,
                                                          timestamp: 0)
        return result == 0
    }

    /// キープ入室したアカウントから音楽を流せる状態か。
    var canStreamMusic: Bool { musicTrackID != 0 && !keptConnections.isEmpty }

    /// キープ入室中のアカウント数。
    var keptCount: Int { keptConnections.count }

    func leave() -> [String: Any] {
        engine?.leaveChannel(nil)
        connected = false
        connectedAsSubAccount = false
        channel = ""
        remoteUID = 0
        videoActive = false
        statusText = "未接続"
        return ["ok": true, "data": ["connected": false]]
    }

    // MARK: - 通話中の操作

    func setMuted(_ muted: Bool) -> [String: Any] {
        engine?.muteLocalAudioStream(muted)
        return ["ok": true, "data": ["muted": muted]]
    }

    func setVideo(_ enabled: Bool) -> [String: Any] {
        videoActive = enabled
        engine?.muteLocalVideoStream(!enabled)
        engine?.enableLocalVideo(enabled)
        if enabled, let engine = engine, let view = localView {
            let canvas = AgoraRtcVideoCanvas()
            canvas.uid = 0
            canvas.view = view
            canvas.renderMode = .hidden
            engine.setupLocalVideo(canvas)
            engine.startPreview()
        } else {
            engine?.stopPreview()
        }
        return ["ok": true, "data": ["video": enabled]]
    }

    func setSpeaker(_ enabled: Bool) -> [String: Any] {
        engine?.setEnableSpeakerphone(enabled)
        return ["ok": true, "data": ["speaker": enabled]]
    }

    // MARK: - 読み上げを相手にも聞こえるようにする

    /// セリフを音声合成し、PCM に変換して Agora のマイク入力（外部音声ソース）として送る。
    /// これで通話相手にも同じセリフが聞こえる。送り終わったらマイク入力に戻す。
    func speak(text: String) -> [String: Any] {
        guard let engine = engine else { return ["ok": false, "error": "通話に参加していません"] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return ["ok": false, "error": "セリフが空です"] }

        engine.setExternalAudioSource(true, sampleRate: speechSampleRate, channels: speechChannels)

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "ja-JP")
        utterance.rate = 0.52
        utterance.pitchMultiplier = 1.15

        let target = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                   sampleRate: Double(speechSampleRate),
                                   channels: AVAudioChannelCount(speechChannels),
                                   interleaved: false)
        speech.write(utterance) { [weak self, weak engine] buffer in
            guard let self = self, let engine = engine else { return }
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                // 送信完了 → 通常のマイク入力に戻す
                engine.setExternalAudioSource(false, sampleRate: self.speechSampleRate, channels: self.speechChannels)
                return
            }
            guard let target = target else { return }
            self.push(pcm, target: target, engine: engine)
        }
        return ["ok": true, "data": ["speaking": true, "text": trimmed]]
    }

    /// 音声バッファを 16bit PCM に変換して Agora に送る。
    private func push(_ buffer: AVAudioPCMBuffer, target: AVAudioFormat, engine: AgoraRtcEngineKit) {
        guard let converter = AVAudioConverter(from: buffer.format, to: target) else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return }
        _ = engine.pushExternalAudioFrameRawData(samples,
                                                  samples: Int(output.frameLength),
                                                  timestamp: 0)
    }

    func status() -> [String: Any] {
        ["ok": true, "data": [
            "connected": connected,
            "channel": channel,
            "remote_uid": remoteUID,
            "video": videoActive,
            "status": statusText,
        ]]
    }

    // MARK: - 映像ビューの受け渡し

    func attachLocalView(_ view: UIView) {
        localView = view
        if videoActive, let engine = engine {
            let canvas = AgoraRtcVideoCanvas()
            canvas.uid = 0
            canvas.view = view
            canvas.renderMode = .hidden
            engine.setupLocalVideo(canvas)
        }
    }

    func attachRemoteView(_ view: UIView) {
        remoteView = view
        if remoteUID != 0, let engine = engine {
            let canvas = AgoraRtcVideoCanvas()
            canvas.uid = remoteUID
            canvas.view = view
            canvas.renderMode = .hidden
            engine.setupRemoteVideo(canvas)
        }
    }

    // MARK: - AgoraRtcEngineDelegate

    func rtcEngine(_ engine: AgoraRtcEngineKit, didJoinedOfUid uid: UInt, elapsed: Int) {
        DispatchQueue.main.async {
            self.remoteUID = uid
            self.statusText = "通話中: \(self.channel)（相手 uid \(uid)）"
            if let view = self.remoteView {
                let canvas = AgoraRtcVideoCanvas()
                canvas.uid = uid
                canvas.view = view
                canvas.renderMode = .hidden
                engine.setupRemoteVideo(canvas)
            }
        }
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, didOfflineOfUid uid: UInt, reason: AgoraUserOfflineReason) {
        DispatchQueue.main.async {
            if self.remoteUID == uid { self.remoteUID = 0 }
            self.statusText = "接続中: \(self.channel)（相手が退出）"
        }
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, connectionChangedTo state: AgoraConnectionState, reason: AgoraConnectionChangedReason) {
        DispatchQueue.main.async {
            switch state {
            case .disconnected: self.connected = false; self.statusText = "未接続"
            case .connecting: self.statusText = "接続中…"
            case .connected: self.connected = true
            case .reconnecting: self.statusText = "再接続中…"
            case .failed: self.connected = false; self.statusText = "接続に失敗しました"
            @unknown default: break
            }
        }
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, didOccurError errorCode: AgoraErrorCode) {
        DispatchQueue.main.async { self.statusText = "エラー: \(errorCode.rawValue)" }
    }
}
