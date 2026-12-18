import SwiftUI
import UIKit

/// Agora の映像を表示する UIView。`isLocal` で自分のカメラ映像か相手の映像かを切り替える。
struct AgoraVideoView: UIViewRepresentable {
    let isLocal: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        if isLocal {
            AgoraManager.shared.attachLocalView(view)
        } else {
            AgoraManager.shared.attachRemoteView(view)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
