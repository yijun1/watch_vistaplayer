import DesignSystem
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 首页（§8）：最近播放缩略图网格（VLC 历史记录风）。
/// 本地文件经系统选择器打开（security-scoped 授权 + bookmark 持久化）。
struct HomeView: View {

    @EnvironmentObject private var model: AppModel
    @Query(sort: \PlaybackHistoryItem.lastPlayedAt, order: .reverse)
    private var recentItems: [PlaybackHistoryItem]

    @State private var showFilePicker = false
    @State private var showURLInput = false
    @State private var showClearConfirmation = false
    @State private var urlText = ""

    /// 选择器可识别的媒体类型：系统 UTI + 按扩展名的动态类型（mkv/avi 等）。
    /// 浏览 tab 的"打开单个文件"复用同一张表。
    static let mediaTypes: [UTType] = {
        var types: [UTType] = [.movie, .video, .audio, .audiovisualContent]
        let extensions = [
            "mkv", "avi", "wmv", "flv", "webm", "ts", "m2ts", "m4v", "mov",
            "mpg", "mpeg", "rmvb", "rm", "vob", "asf", "3gp",
            "mp3", "flac", "aac", "ogg", "opus", "wav", "m4a", "wma", "ape", "mka",
        ]
        types += extensions.compactMap { UTType(filenameExtension: $0) }
        return types
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                recentSection
                    .padding()
            }
            .background(DSColor.background.ignoresSafeArea())
            .navigationTitle(Text(L("最近播放")))
            .toolbar {
                if !recentItems.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .destructive) {
                            showClearConfirmation = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .foregroundStyle(DSColor.accent)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .confirmationDialog(Text(L("清除全部播放记录？")), isPresented: $showClearConfirmation, titleVisibility: .visible) {
            Button(L("清除全部"), role: .destructive) {
                model.history.deleteAll()
            }
            Button(L("取消"), role: .cancel) {}
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: Self.mediaTypes) { result in
            if case .success(let url) = result {
                model.open(url: url)
            }
        }
        .sheet(isPresented: $showURLInput) {
            urlInputSheet
        }
    }

    // MARK: - 最近播放网格

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if recentItems.isEmpty {
                emptyState
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 160), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(recentItems) { item in
                        Button {
                            model.open(historyItem: item)
                        } label: {
                            RecentCard(item: item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                model.history.delete(item)
                            } label: {
                                Label(L("删除记录"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    /// 空状态：引导首次使用（打开本地文件 / 添加 URL）。
    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "play.rectangle.on.rectangle")
                .font(.system(size: 44))
                .foregroundStyle(DSColor.accent)
            Text(L("暂无播放记录"))
                .font(.headline)
                .foregroundStyle(DSColor.textPrimary)
            Text(L("打开一个视频，这里会显示你的观看进度"))
                .font(.subheadline)
                .foregroundStyle(DSColor.textSecondary)
            HStack(spacing: 12) {
                Button {
                    showFilePicker = true
                } label: {
                    Label(L("打开本地文件"), systemImage: "folder")
                }
                Button {
                    showURLInput = true
                } label: {
                    Label(L("添加 URL"), systemImage: "link")
                }
            }
            .buttonStyle(.bordered)
            .tint(DSColor.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .dsPanel(cornerRadius: 16)
    }

    // MARK: - 添加 URL（§5 URL 流：http(s)/HLS 直接透传 mpv）

    private var urlInputSheet: some View {
        NavigationStack {
            Form {
                TextField(L("https://example.com/video.mkv"), text: $urlText)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            .navigationTitle(Text(L("打开 URL")))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("取消")) { showURLInput = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("打开")) { openURLFromInput() }
                        .disabled(parsedInputURL == nil)
                }
            }
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }

    /// 仅接受 http/https（HLS/直链），与 ATS 策略一致。
    private var parsedInputURL: URL? {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespaces)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private func openURLFromInput() {
        guard let url = parsedInputURL else { return }
        showURLInput = false
        urlText = ""
        model.open(url: url)
    }
}

/// 最近播放卡片（VLC History 风）：16:9 缩略图 + 底部进度条 + 标题/时间。
private struct RecentCard: View {

    @EnvironmentObject private var model: AppModel
    let item: PlaybackHistoryItem

    @State private var thumbnail: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                thumbnailArea
                // 底部进度条（橙色，贴缩略图下缘）。
                GeometryReader { proxy in
                    Rectangle()
                        .fill(DSColor.panelStroke)
                        .frame(height: 3)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(DSColor.accent)
                                .frame(width: proxy.size.width * item.progress, height: 3)
                        }
                }
                .frame(height: 3)
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(item.fileName)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DSColor.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack {
                Text(item.lastPlayedAt.formatted(.relative(presentation: .named)))
                Spacer()
                if item.duration > 0 {
                    Text(String(format: L("%@ / %@"),
                                AppModel.formatTime(item.position),
                                AppModel.formatTime(item.duration)))
                        .monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(DSColor.textSecondary)
        }
        .task(id: item.filePath) {
            if let cached = model.cachedHistoryThumbnail(for: item) {
                thumbnail = cached
                return
            }
            thumbnail = await model.historyThumbnail(for: item)
        }
    }

    private var thumbnailArea: some View {
        ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                DSColor.panelBackground
                Image(systemName: "film")
                    .font(.title)
                    .foregroundStyle(DSColor.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

#Preview {
    HomeView()
        .environmentObject(AppModel())
}
