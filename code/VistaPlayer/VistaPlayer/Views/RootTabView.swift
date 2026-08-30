import DesignSystem
import MPVCore
import PlayerKit
import SwiftUI

/// 根标签页（§8，VLC 式底栏）：播放（最近播放）/ 浏览（媒体源）/ 设置。
/// 播放器以 fullScreenCover 覆盖在 TabView 之上；PiP 激活时收起，
/// 渲染由 .background 里的隐藏宿主续命（PiP 帧源不断流）。
struct RootTabView: View {

    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView {
            HomeView()
                .tabItem {
                    Label(L("播放"), systemImage: "play.rectangle.on.rectangle")
                }
            MediaSourceBrowserView()
                .tabItem {
                    Label(L("浏览"), systemImage: "folder.fill")
                }
            SettingsView(settings: model.settings)
                .tabItem {
                    Label(L("设置"), systemImage: "gearshape")
                }
        }
        .tint(DSColor.accent)
        .preferredColorScheme(.dark)
        // 界面语言即时切换（§7 AppLanguage）；locale 驱动格式化，
        // .id 驱动整棵视图树按新语言重建（Bundle 查表已被 RuntimeLocalization 重定向）。
        .environment(\.locale, model.settings.appLanguage.locale ?? .autoupdatingCurrent)
        .id(model.settings.appLanguage)
        .fullScreenCover(isPresented: $model.isPlayerPresented) {
            PlayerView(info: model.core.info)
                .environmentObject(model)
        }
        .background {
            // PiP 显示层宿主：独立 background，身份稳定——PiP 进行中
            // displayLayer 绝不能被 SwiftUI 重建拔出窗口（否则小窗黑屏）。
            if let pip = model.pip {
                PiPContainerView(controller: pip)
                    .frame(width: 2, height: 2)
                    .allowsHitTesting(false)
            }
        }
        .background {
            // PiP 激活且主播放窗收起期间：隐藏渲染宿主接管渲染层——
            // draw 链不能断（渲染停则 PiP 帧源断流）。固定 16:9 尺寸即可，
            // 读回按视频宽高比裁剪主 FBO，比例由内容侧保证。
            if model.pipActive, let renderer = model.renderer {
                VideoRenderView(renderer: renderer)
                    .frame(width: 640, height: 360)
                    .allowsHitTesting(false)
                    .opacity(0.01)
            }
        }
    }
}

#Preview {
    RootTabView()
        .environmentObject(AppModel())
}
