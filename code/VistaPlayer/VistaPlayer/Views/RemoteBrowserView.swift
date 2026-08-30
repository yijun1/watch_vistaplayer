import DesignSystem
import MediaSources
import SwiftUI

/// 远端目录浏览（§5，SMB/WebDAV 通用）：目录下钻复用同一 source，
/// 文件点击经 `AppModel.openRemote` 解析播放地址（SMB 走 stream_cb，WebDAV 为 http(s) 直链）。
struct RemoteBrowserView: View {

    @EnvironmentObject private var model: AppModel

    let source: any MediaSource
    /// 路径语义随源：SMB 为 share 内相对路径，WebDAV 为服务器绝对路径；
    /// 根目录统一传 ""。
    let path: String
    let title: String

    @State private var items: [MediaItem] = []
    @State private var isLoading = true
    @State private var loadError: String?

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError {
                ContentUnavailableView {
                    Label(L("无法读取目录"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button(L("重试")) { Task { await load() } }
                }
            } else if items.isEmpty {
                ContentUnavailableView {
                    Label(L("空文件夹"), systemImage: "folder")
                } description: {
                    Text(L("该文件夹内没有可显示的内容"))
                }
            } else {
                List(items) { item in
                    row(for: item)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(DSColor.background.ignoresSafeArea())
        .navigationTitle(title)
        .task {
            await load()
        }
    }

    @ViewBuilder
    private func row(for item: MediaItem) -> some View {
        switch item.kind {
        case .directory:
            NavigationLink {
                // 下钻：path 语义随源（SMB/WebDAV 为路径），统一传 item.path。
                RemoteBrowserView(source: source, path: item.path, title: item.name)
            } label: {
                itemLabel(item, icon: "folder.fill", tint: DSColor.accent)
            }
        case .video, .audio:
            Button {
                Task { await model.openRemote(item: item, source: source) }
            } label: {
                itemLabel(item, icon: item.kind == .video ? "film" : "waveform",
                          tint: DSColor.textSecondary)
            }
        case .other:
            itemLabel(item, icon: "doc", tint: DSColor.textSecondary)
                .foregroundStyle(DSColor.textSecondary)
        }
    }

    /// 条目行：名称 + 修改时间（副标题），文件右侧显示大小（同 LocalFolderBrowserView 呈现）。
    private func itemLabel(_ item: MediaItem, icon: String, tint: Color) -> some View {
        Label {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .foregroundStyle(DSColor.textPrimary)
                        .lineLimit(1)
                    if let modifiedAt = item.modifiedAt {
                        Text(modifiedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(DSColor.textSecondary)
                    }
                }
                Spacer()
                if let size = item.size, item.kind != .directory {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(tint)
        }
    }

    private func load() async {
        isLoading = true
        loadError = nil
        do {
            items = try await source.browse(path: path)
        } catch {
            items = []
            loadError = mediaSourceErrorText(error)
        }
        isLoading = false
    }
}

/// MediaSourceError → 用户可读文案（关联值直接透出服务器/网络层消息）。
func mediaSourceErrorText(_ error: any Error) -> String {
    guard let sourceError = error as? MediaSourceError else {
        return error.localizedDescription
    }
    switch sourceError {
    case .authenticationFailed:
        return L("认证失败，请检查用户名和密码")
    case .invalidBookmark:
        return L("授权失效，请重新添加")
    case .connectionFailed(let message),
         .invalidResponse(let message),
         .accessDenied(let message),
         .notImplemented(let message):
        return message
    }
}
