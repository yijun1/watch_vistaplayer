import UIKit

/// 屏幕方向控制（§6 系统集成，VLC 风横屏播放）：
/// 非播放界面 iPhone 仅竖屏（iPad 全方向）；进入播放放开旋转，
/// 横屏视频自动转横屏；播放页可锁定当前方向。
/// 经 AppDelegate `supportedInterfaceOrientationsFor` 生效。
@MainActor
final class OrientationController {

    static let shared = OrientationController()

    /// AppDelegate 查询的当前允许方向。
    private(set) var supportedOrientations: UIInterfaceOrientationMask =
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait

    private var inPlayback = false
    private(set) var isLocked = false

    /// 几何更新请求的代际标记：新请求使旧的待重试请求失效（见 performRequest）。
    private var requestToken = 0

    private init() {}

    /// 进入播放：放开旋转（iPhone 禁止 upsideDown）。
    func enterPlayback() {
        inPlayback = true
        isLocked = false
        apply()
    }

    /// 退出播放：解除锁定并收回竖屏（iPad 保持全方向）。
    func exitPlayback() {
        inPlayback = false
        isLocked = false
        apply()
        if UIDevice.current.userInterfaceIdiom != .pad {
            request(.portrait)
        }
    }

    /// 锁定/解锁当前方向（播放页锁定按钮）。
    func setLocked(_ locked: Bool) {
        isLocked = locked
        apply()
    }

    /// 横屏视频进入播放时自动转横屏（未锁定时才生效）。
    func rotateToLandscape() {
        guard inPlayback, !isLocked else { return }
        // 依据设备当前朝向选单一方向：部分系统版本对双方向 mask 的
        // 请求校验更严格（实测 iOS 26 模拟器 .landscape 被拒而单一方向可用）。
        let device = UIDevice.current.orientation
        request(device == .landscapeRight ? .landscapeLeft : .landscapeRight)
    }

    /// 播放页方向切换按钮：竖屏 → 横屏，横屏 → 竖屏。
    /// 未在播放或方向已锁定时忽略并返回 false。
    @discardableResult
    func toggleOrientation() -> Bool {
        guard inPlayback, !isLocked else { return false }
        if currentInterfaceOrientation().isLandscape {
            request(.portrait)
        } else {
            let device = UIDevice.current.orientation
            request(device == .landscapeRight ? .landscapeLeft : .landscapeRight)
        }
        return true
    }

    // MARK: - 私有

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    private func apply() {
        if isLocked {
            supportedOrientations = Self.mask(for: currentInterfaceOrientation())
        } else if inPlayback {
            supportedOrientations = isPad ? .all : .allButUpsideDown
        } else {
            supportedOrientations = isPad ? .all : .portrait
        }
        // UIKit 对每个 VC 缓存方向白名单；变更后必须主动失效缓存，
        // 否则 requestGeometryUpdate 按旧缓存校验失败（UISceneErrorDomain 101）。
        invalidateOrientationCaches()
    }

    /// 失效整条 VC 链（root → presented）的方向缓存。
    /// UIKit 按 VC 缓存方向白名单；requestGeometryUpdate 校验时可能读到
    /// root 在启动期（竖屏）缓存的旧值，必须逐层失效（实测 iOS 26）。
    private func invalidateOrientationCaches() {
        var vc = activeWindowScene()?.windows.first?.rootViewController
        while let current = vc {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            vc = current.presentedViewController
        }
    }

    private func currentInterfaceOrientation() -> UIInterfaceOrientation {
        activeWindowScene()?.interfaceOrientation ?? .portrait
    }

    private func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    /// 请求系统立即转向目标方向集合（当前方向不在 mask 内时触发旋转）。
    private func request(_ mask: UIInterfaceOrientationMask) {
        requestToken += 1
        invalidateOrientationCaches()
        performRequest(mask, attempt: 0, token: requestToken)
    }

    /// 实际发起几何更新请求。VC 方向缓存经 setNeedsUpdate 异步刷新，
    /// 刷新完成前请求会按旧缓存校验被拒（UISceneErrorDomain 101），
    /// 故被拒时按固定间隔重试（实测 iOS 26 缓存刷新滞后可达 ~0.5s）。
    /// token 失配说明已有更新的请求（如退出播放收回竖屏），直接放弃。
    private func performRequest(_ mask: UIInterfaceOrientationMask, attempt: Int, token: Int) {
        guard token == requestToken, let scene = activeWindowScene() else { return }
        let delay: TimeInterval = attempt == 0 ? 0.05 : 0.15
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { [weak self] error in
                let nsError = error as NSError
                guard nsError.domain == "UISceneErrorDomain", nsError.code == 101,
                      let self, attempt < 20 else {
                    NSLog("[OrientationController] requestGeometryUpdate 被拒: \(error)")
                    return
                }
                performRequest(mask, attempt: attempt + 1, token: token)
            }
        }
    }

    private static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }
}
