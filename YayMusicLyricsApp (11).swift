import SwiftUI
import WebKit

@main
struct YayMusicLyricsApp: App {
    @StateObject private var session = SessionStore()

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .topTrailing) {
                ContentView(session: session)
                    .ignoresSafeArea()
                // ビデオ通話中はカメラ映像を右上に小さく重ねて表示する
                AgoraOverlay()
                    .padding(.top, 48)
                    .padding(.trailing, 12)
            }
            .preferredColorScheme(.dark)
        }
    }
}

/// Agora の映像を表示する小窓（ビデオON時のみ）。
struct AgoraOverlay: View {
    @ObservedObject private var agora = AgoraManager.shared

    var body: some View {
        if agora.videoActive {
            VStack(spacing: 6) {
                AgoraVideoView(isLocal: false)
                    .frame(width: 120, height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.3)))
                AgoraVideoView(isLocal: true)
                    .frame(width: 80, height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.3)))
            }
        }
    }
}

struct ContentView: UIViewRepresentable {
    let session: SessionStore

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // 音楽・マイクなどはユーザー操作で開始する（自動再生させない）
        configuration.mediaTypesRequiringUserActionForPlayback = [.audio, .video]

        // Yay!サーバー接続用のブリッジ（window.webkit.messageHandlers.yay）
        let controller = WKUserContentController()
        if #available(iOS 14.0, *) {
            controller.addScriptMessageHandler(context.coordinator.bridge,
                                               contentWorld: .page,
                                               name: YayBridge.handlerName)
        } else {
            controller.add(context.coordinator.bridge, name: YayBridge.handlerName)
        }
        // JS側のラッパー（window.yayCall）を先に注入しておく
        controller.addUserScript(WKUserScript(source: Coordinator.jsWrapper,
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true))
        configuration.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 20/255, green: 20/255, blue: 20/255, alpha: 1)
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.bridge.attach(to: webView)

        // XcodeGenのコピー方法によっては Resources 配下が平坦化されるため、サブディレクトリ→ルートの順に探す。
        let bundled = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Resources")
            ?? Bundle.main.url(forResource: "index", withExtension: "html")
        if let url = bundled {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator {
        let bridge: YayBridge

        init(session: SessionStore) {
            bridge = YayBridge(api: YayAPI(session: session))
        }

        /// JS側から `yayCall('method', {params})` で呼べるラッパー。
        /// メッセージハンドラが返り値対応（WithReply）なら値を返し、
        /// 非対応環境では `window.__yayResolve(id, result)` で受け取る。
        static let jsWrapper = """
        (function () {
          window.__yayPending = window.__yayPending || {};
          window.__yayResolve = function (id, result) {
            var pending = window.__yayPending[id];
            if (pending) { delete window.__yayPending[id]; pending(result); }
          };
          window.yayCall = function (method, params) {
            var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.yay;
            if (!handler) return Promise.reject(new Error('Yayブリッジがありません（ブラウザ表示中）'));
            var id = 'req_' + Date.now() + '_' + Math.floor(Math.random() * 100000);
            return new Promise(function (resolve) {
              window.__yayPending[id] = resolve;
              var body = { id: id, method: method, params: params || {} };
              var maybe = handler.postMessage(body);
              if (maybe && typeof maybe.then === 'function') {
                maybe.then(function (result) { window.__yayResolve(id, result); });
              }
            });
          };
        })();
        """
    }
}
