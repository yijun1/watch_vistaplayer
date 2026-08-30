import DesignSystem
import SwiftUI
import UIKit

/// Wi-Fi 上传设置页（§5，VLC WiFi Sharing 风）：
/// 开关 + 浏览器访问地址 + 使用说明。文件落盘到 App Documents（文件 App 可见）。
struct WiFiUploadView: View {

    @EnvironmentObject private var model: AppModel

    private var server: WiFiUploadServer { model.wifiUpload }

    var body: some View {
        Form {
            Section {
                Toggle(L("启用 Wi-Fi 上传"), isOn: Binding(
                    get: { server.isRunning },
                    set: { server.setEnabled($0) }
                ))
                if server.isRunning, let address = server.address {
                    HStack {
                        Text(address)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = address
                            model.osd.show(L("已复制"), icon: "doc.on.doc")
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                    }
                    HStack {
                        Text(L("安全码"))
                        Spacer()
                        Text(server.securityCode)
                            .font(.title3.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DSColor.accent)
                            .textSelection(.enabled)
                    }
                }
                if let error = server.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } footer: {
                Text(L("与 iPhone 处于同一局域网的设备，用浏览器打开上方地址并输入安全码即可上传。离开本页会自动停止服务。"))
            }

            Section {
                Text(L("网页支持拖拽文件到窗口直接上传；可新建文件夹、进入子文件夹后上传。"))
                Text(L("文件保存在「文件」App 的 VistaPlayer 文稿目录，可在浏览页直接播放。"))
                Text(L("访问地址的端口随机生成（1111–9999），有效期 12 小时，过期自动更换。"))
                Text(L("上传期间请保持应用在前台；切换后台会暂停服务。"))
            } header: {
                Text(L("说明"))
            }
        }
        .navigationTitle(Text(L("Wi-Fi 上传")))
        .tint(DSColor.accent)
        // 离开本页自动停止服务（§6 安全：服务只在页面可见时运行）。
        .onDisappear {
            if server.isRunning {
                server.setEnabled(false)
            }
        }
    }
}

#Preview {
    WiFiUploadView()
        .environmentObject(AppModel())
}
