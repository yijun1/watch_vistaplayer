import DesignSystem
import MediaSources
import SwiftUI
import UniformTypeIdentifiers

/// 浏览页（§5/§8，VLC 浏览 tab 风）：本地授权文件夹 + 网络源入口 + 添加 URL。
struct MediaSourceBrowserView: View {

    @EnvironmentObject private var model: AppModel

    @State private var showFolderPicker = false
    @State private var showFilePicker = false
    @State private var showURLInput = false
    @State private var urlText = ""
    @State private var showAddServer = false
    @State private var editingServer: RemoteServer?

    /// App 文稿目录（Wi-Fi 上传/文件 App 拷贝的落点）。
    private static let documentsPath = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0].path

    var body: some View {
        NavigationStack {
            List {
                localSection
                networkSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DSColor.background.ignoresSafeArea())
            .navigationTitle(Text(L("浏览")))
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showURLInput) {
            urlInputSheet
        }
        .sheet(isPresented: $showAddServer) {
            AddServerView()
        }
        .sheet(item: $editingServer) { server in
            AddServerView(editing: server)
        }
    }

    // MARK: - 本地

    private var localSection: some View {
        Section(L("本地")) {
            // App 文稿目录：Wi-Fi 上传/文件 App 拷贝的落点，直接可播。
            NavigationLink {
                LocalFolderBrowserView(path: Self.documentsPath, title: L("文稿"))
            } label: {
                Label(L("文稿"), systemImage: "internaldrive")
            }
            ForEach(model.localRoots, id: \.path) { root in
                NavigationLink {
                    LocalFolderBrowserView(path: root.path, title: root.lastPathComponent)
                } label: {
                    Label(root.lastPathComponent, systemImage: "folder.fill")
                }
                .swipeActions {
                    Button(role: .destructive) {
                        model.removeLocalRoot(root)
                    } label: {
                        Label(L("移除"), systemImage: "xmark.circle")
                    }
                }
            }
            Button {
                showFolderPicker = true
            } label: {
                Label(L("添加文件夹"), systemImage: "plus")
            }
            // fileImporter 挂到各自按钮上：同一视图挂多个 fileImporter 时
            // 先挂的会被后挂的压制（实测 iOS 26 文件夹选择器不弹出）。
            .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    model.addLocalRootAndPlay(url)
                }
            }
            Button {
                showFilePicker = true
            } label: {
                Label(L("打开单个文件"), systemImage: "doc")
            }
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: HomeView.mediaTypes) { result in
                if case .success(let url) = result {
                    model.open(url: url)
                }
            }
        }
        .listRowBackground(DSColor.secondaryBackground)
    }

    // MARK: - 网络

    private var networkSection: some View {
        Section(L("网络")) {
            NavigationLink {
                WiFiUploadView()
            } label: {
                Label(L("Wi-Fi 上传"), systemImage: "wifi")
            }
            ForEach(model.remoteServers.servers) { server in
                NavigationLink {
                    if let source = model.remoteServers.makeSource(for: server) {
                        RemoteBrowserView(
                            source: source,
                            path: "",
                            title: server.displayName
                        )
                    } else {
                        ContentUnavailableView(
                            L("无法浏览"),
                            systemImage: "exclamationmark.triangle",
                            description: Text(L("服务器地址无效，请编辑服务器信息后重试。"))
                        )
                    }
                } label: {
                    Label {
                        HStack {
                            Text(server.displayName)
                            Spacer()
                            Text(server.host)
                                .font(.caption)
                                .foregroundStyle(DSColor.textSecondary)
                                .lineLimit(1)
                        }
                    } icon: {
                        Image(systemName: Self.icon(for: server.kind))
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        model.remoteServers.remove(server)
                    } label: {
                        Label(L("删除"), systemImage: "trash")
                    }
                    Button {
                        editingServer = server
                    } label: {
                        Label(L("编辑"), systemImage: "pencil")
                    }
                    .tint(DSColor.accent)
                }
            }
            Button {
                showAddServer = true
            } label: {
                Label(L("添加服务器"), systemImage: "plus")
            }
            Button {
                showURLInput = true
            } label: {
                Label(L("添加 URL"), systemImage: "link")
            }
        }
        .listRowBackground(DSColor.secondaryBackground)
    }

    /// 服务器类型图标：SMB 为外接存储，WebDAV 为地球。
    private static func icon(for kind: RemoteServer.Kind) -> String {
        switch kind {
        case .smb: return "externaldrive.connected.to.line.below"
        case .webdav: return "globe"
        }
    }

    // MARK: - 添加 URL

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

#Preview {
    MediaSourceBrowserView()
        .environmentObject(AppModel())
}
