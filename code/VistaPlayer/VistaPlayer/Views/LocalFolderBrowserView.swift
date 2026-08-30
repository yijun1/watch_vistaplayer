import DesignSystem
import MediaSources
import SwiftUI

/// 本地文件夹浏览（§5 Local）：目录下钻 + 排序 + 单文件播放/全部播放。
struct LocalFolderBrowserView: View {

    @EnvironmentObject private var model: AppModel

    let path: String
    let title: String

    @State private var items: [MediaItem] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var sortOrder: SortOrder = .name

    private enum SortOrder: String, CaseIterable, Identifiable {
        case name, date, size
        var id: String { rawValue }
        var titleKey: String {
            switch self {
            case .name: "名称"
            case .date: "日期"
            case .size: "大小"
            }
        }
    }

    /// 排序结果：目录始终在前（与 LocalSource 默认一致），其余按所选键。
    private var sortedItems: [MediaItem] {
        items.sorted { lhs, rhs in
            if (lhs.kind == .directory) != (rhs.kind == .directory) {
                return lhs.kind == .directory
            }
            switch sortOrder {
            case .name:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .date:
                return (lhs.modifiedAt ?? .distantPast) > (rhs.modifiedAt ?? .distantPast)
            case .size:
                return (lhs.size ?? 0) > (rhs.size ?? 0)
            }
        }
    }

    /// 当前目录内可播放文件（全部播放用）。
    private var playableURLs: [URL] {
        sortedItems
            .filter { $0.kind == .video || $0.kind == .audio }
            .map { URL(fileURLWithPath: $0.path) }
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError {
                ContentUnavailableView {
                    Label(L("无法读取文件夹"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                }
            } else if items.isEmpty {
                ContentUnavailableView {
                    Label(L("空文件夹"), systemImage: "folder")
                } description: {
                    Text(L("该文件夹内没有可显示的内容"))
                }
            } else {
                List(sortedItems) { item in
                    row(for: item)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(DSColor.background.ignoresSafeArea())
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker(L("排序方式"), selection: $sortOrder) {
                        ForEach(SortOrder.allCases) { order in
                            Text(L(order.titleKey)).tag(order)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.open(urls: playableURLs)
                } label: {
                    Image(systemName: "play.fill")
                }
                .disabled(playableURLs.isEmpty)
            }
        }
        .task {
            await load()
        }
    }

    @ViewBuilder
    private func row(for item: MediaItem) -> some View {
        switch item.kind {
        case .directory:
            NavigationLink {
                LocalFolderBrowserView(path: item.path, title: item.name)
            } label: {
                itemLabel(item, icon: "folder.fill", tint: DSColor.accent)
            }
        case .video, .audio:
            Button {
                // 以当前目录为播放列表，从点击项开始连播（§4）。
                let urls = playableURLs
                let target = URL(fileURLWithPath: item.path)
                model.open(urls: urls, startIndex: urls.firstIndex(of: target) ?? 0)
            } label: {
                itemLabel(item, icon: item.kind == .video ? "film" : "waveform",
                          tint: DSColor.textSecondary)
            }
        case .other:
            itemLabel(item, icon: "doc", tint: DSColor.textSecondary)
                .foregroundStyle(DSColor.textSecondary)
        }
    }

    private func itemLabel(_ item: MediaItem, icon: String, tint: Color) -> some View {
        Label {
            HStack {
                Text(item.name)
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(1)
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
        do {
            items = try await model.localSource.browse(path: path)
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }
}

#Preview {
    NavigationStack {
        LocalFolderBrowserView(path: "", title: "文件夹")
            .environmentObject(AppModel())
    }
}
