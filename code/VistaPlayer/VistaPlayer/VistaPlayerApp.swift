import SwiftData
import SwiftUI
import UIKit

/// AppDelegate 适配（§6 横屏）：方向白名单由 OrientationController 按播放态动态给出。
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationController.shared.supportedOrientations
    }
}

@main
struct VistaPlayerApp: App {

    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(model)
                .onChange(of: scenePhase) { _, phase in
                    model.handleScenePhase(phase)
                }
                // 系统入口整合（§5）："打开方式"/隔空投送的文件。
                .onOpenURL { url in
                    model.handleIncomingURL(url)
                }
        }
        // SwiftData 模型容器（PlaybackHistoryItem，§7）
        .modelContainer(model.container)
    }
}
