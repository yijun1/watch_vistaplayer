import DesignSystem
import SwiftUI

/// 添加/编辑远端服务器（§5 SMB/WebDAV）：元数据存 UserDefaults（RemoteServerStore），
/// 密码写 Keychain；编辑已有服务器时密码留空表示不变。
struct AddServerView: View {

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// 编辑已有服务器时传入；nil 为新增。
    let editing: RemoteServer?

    @State private var kind: RemoteServer.Kind
    @State private var name: String
    @State private var host: String
    @State private var port: String
    @State private var rootPath: String
    @State private var username: String
    @State private var password = ""

    init(editing: RemoteServer? = nil) {
        self.editing = editing
        let kind = editing?.kind ?? .smb
        _kind = State(initialValue: kind)
        _name = State(initialValue: editing?.name ?? "")
        _host = State(initialValue: editing?.host ?? "")
        _port = State(initialValue: String(editing?.port ?? RemoteServer.defaultPort(for: kind)))
        _rootPath = State(initialValue: editing?.rootPath ?? "")
        _username = State(initialValue: editing?.username ?? "")
    }

    /// 保存条件：主机非空、端口为合法端口号；SMB 还需共享名（WebDAV 根路径可空=根集合）。
    private var canSave: Bool {
        guard !host.trimmingCharacters(in: .whitespaces).isEmpty,
              let portNumber = Int(port), (1...65535).contains(portNumber)
        else { return false }
        return kind == .webdav || !rootPath.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("类型"), selection: $kind) {
                        Text("SMB").tag(RemoteServer.Kind.smb)
                        Text("WebDAV").tag(RemoteServer.Kind.webdav)
                    }
                    .onChange(of: kind) { oldKind, newKind in
                        // 端口仍是旧类型默认值（用户未手改）时才跟随类型切换。
                        if port == String(RemoteServer.defaultPort(for: oldKind)) {
                            port = String(RemoteServer.defaultPort(for: newKind))
                        }
                    }
                }
                Section {
                    TextField(L("名称（可选）"), text: $name)
                    TextField(L("主机"), text: $host)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(L("端口"), text: $port)
                        .keyboardType(.numberPad)
                    TextField(kind == .smb ? L("共享名") : L("根路径"), text: $rootPath)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                Section {
                    TextField(L("用户名（可选）"), text: $username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField(editing == nil ? L("可选") : L("留空表示不变"), text: $password)
                } header: {
                    Text(L("登录凭证"))
                }
            }
            .navigationTitle(Text(L(editing == nil ? "添加服务器" : "编辑服务器")))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("保存")) { save() }
                        .disabled(!canSave)
                }
            }
            .tint(DSColor.accent)
        }
        .preferredColorScheme(.dark)
    }

    private func save() {
        var path = rootPath.trimmingCharacters(in: .whitespaces)
        // WebDAV 根路径统一补前导斜杠（如 dav → /dav）；SMB 共享名原样保存。
        if kind == .webdav, !path.isEmpty, !path.hasPrefix("/") {
            path = "/" + path
        }
        let server = RemoteServer(
            id: editing?.id ?? UUID(),
            kind: kind,
            name: name.trimmingCharacters(in: .whitespaces),
            host: host.trimmingCharacters(in: .whitespaces),
            port: Int(port) ?? RemoteServer.defaultPort(for: kind),
            rootPath: path,
            username: username.trimmingCharacters(in: .whitespaces)
        )
        model.remoteServers.save(server, password: password)
        dismiss()
    }
}
