# Yay Music Lyrics — unsigned iOS build project

動画のUIを参考にした GUI を SwiftUI/WKWebView で包んだ iOS アプリです。
Yay! サーバー（api.yay.space）に接続できます：Account タブでメールアドレス・パスワードでログインすると、プロフィール・フォロー中ユーザー・通話の参加者情報を取得します。Debug タブに通話（会議）IDを入れると、参加者・役割・Agoraチャンネル名をサーバーから表示します。

- ログイン情報は端末の Keychain に保存されます。
- このアプリは既存の Yay! サーバーAPIに通常のクライアントとして接続するもので、認証の傍受やサーバー側の制御は行いません。
- 通話の音声・映像は Agora RTC（AgoraRtcKit）で送受信します。Home タブの「Agora 音声・映像通話」で参加・ビデオ・退出を操作します。
- ブラウザで index.html を開いた場合はサーバー接続は使えず、デモ表示になります（音楽・歌詞は動作）。

## Agora 通話の使い方

1. [agora.io](https://www.agora.io/) で無料アカウントを作り、プロジェクトの **App ID** を取得する（音声・映像には App ID が必要）
2. アプリで Yay! にログインし、Debug タブで通話（会議）ID を入れて「取得」
3. Home タブの「Agora 音声・映像通話」に App ID を入れて「通話へ参加」
   - 通話IDから Yay! サーバーの `agora_rtm_token`（トークン・チャンネル名・UID）を取得して参加します
   - 「ビデオ ON」でカメラ映像を送受信（右上に小窓表示）、「退出」で切断
   - Speaker / Microphone ボタンも通話中は Agora の音声に連動します

Agora の App ID が無い場合は参加できません（エラーメッセージを表示します）。

## 画面（下部タブ）

- **Home**: 通話画面風のUI（参加者枠グリッド、王冠/モデレーターバッジ、マイク状態、Speaker/Microphone/Clear/Leave、YourSelf、機能パネル）
- **Music**: iTunes Search API によるオンライン検索（約30秒の試聴音源の再生・ダウンロード）、端末の音声ファイル選択、LRC対応の歌詞同期、シーク・音量
- **Account**: ローカルの表示名保存、Yay! ログイン、複数アカウントの登録（入室 / キープ入室 / キープ退出）
- **Debug**: 参加者一覧（UUIDコピー・マイク切替）、状態表示、自分の設定（AutoL/ゴースト/ロック枠/サプライズモード/音量最大）、友達の招待、イベント履歴

## 複数アカウントの入室

Account タブの「複数アカウント」で、別アカウントのメール・パスワード・表示名を登録できます（パスワードは Keychain 保存）。

- **入室**: そのアカウントで約6秒だけ通話に入る
- **キープ入室**: `joinChannelEx` で入室したまま保持（複数可）。自分のメイン接続とは別の接続として同時に入れます
- **キープ退出**: そのアカウントのキープ入室を終了（残り人数を表示）
- サプライズモード ON のときは、登録済みアカウントが自動でキープ入室します

入室中もログイン情報は元のアカウントに戻すので、アプリの表示は変わりません。

歌詞は api.lyrics.ovh から取得できた場合のみ表示します（取得できない曲は「歌詞なし」）。
参加者が参加したとき・曲の再生開始時には画面上部に通知バナーが出ます。

## Build on Windows using GitHub Actions

1. Create a GitHub repository.
2. Upload the **contents** of this folder (including the hidden `.github` directory).
3. Open the repository's **Actions** tab.
4. Select **Build unsigned iOS IPA** and choose **Run workflow**.
5. When the workflow finishes, open its run and find the artifact named `Yay-Music-Lyrics-unsigned-IPA`.

The workflow runs Xcode on GitHub's hosted macOS runner, so a Mac is not needed locally. The artifact is an unsigned IPA package for build/output purposes. It is not signed for installation and ordinary iPhones generally will not install or launch it as-is.

## Notes

- Minimum deployment target: iOS 15.
- Bundle identifier: `com.example.yaymusiclyrics` (change it in `project.yml` if you own a suitable identifier).
- The HTML is bundled as `YayMusicLyrics/Resources/index.html`.
- This is an independent local demo app; no private Yay! APIs, authentication interception, or server-side controls are included.
- 他人のクライアントに偽のエラーを表示する・スパム投稿する等の妨害機能は含みません。
