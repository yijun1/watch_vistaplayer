import AVFoundation
import SwiftUI
import UIKit

/// PiP 显示层宿主（§6）：AVSampleBufferDisplayLayer 必须真实挂在窗口
/// 层级中系统 PiP 才能启动；以 2×2 近乎透明的视图藏在渲染层后方。
struct PiPContainerView: UIViewRepresentable {

    let controller: PiPController

    /// 宿主视图：在 layoutSubviews 中同步 displayLayer 尺寸。
    /// 只在 updateUIView 里赋值会拿到尚未布局的 .zero bounds，且之后无状态
    /// 变化便不再回调——零尺寸的 displayLayer 会让 startPictureInPicture
    /// 直接失败（PiP 按钮看似无效）。
    final class HostView: UIView {
        private let pipLayer: AVSampleBufferDisplayLayer

        init(displayLayer: AVSampleBufferDisplayLayer) {
            pipLayer = displayLayer
            super.init(frame: .zero)
            displayLayer.videoGravity = .resizeAspect
            layer.addSublayer(displayLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            pipLayer.frame = bounds
        }
    }

    func makeUIView(context: Context) -> UIView {
        let view = HostView(displayLayer: controller.displayLayer)
        // 回填宿主引用：启动前据此确认显示层确已挂入窗口。
        controller.hostView = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
